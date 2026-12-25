// Builds the five ad videos from footage of the real app.
//
//   1. OUT=<clips> flutter test --no-pub tools/ad_footage_test.dart
//   2. node tools/ad_videos.mjs <clips> <out> <sfx folder of the hyperframes media-use skill>
//   3. npx hyperframes render <out>/<name> -o <name>.mp4     (once per video)
//
// Each video is a list of scenes; the camera, titles, sounds and end card
// follow from it. Times inside a scene are seconds of its source clip.
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const [clips, out, sfx] = process.argv.slice(2);
if (!sfx) throw new Error('usage: node tools/ad_videos.mjs <clips> <out> <sfx>');
const site = join(import.meta.dirname, '../website/assets');

// `cam` is [clip second, zoom, height in the middle of the view], in the app's
// own points (a phone is 390 x 844). `*word*` is the accent, `|` a line break.
// `cut` continues in the same window instead of sliding a new screen in.
const typing = 'typing', reply = 'pop';
const videos = {
  overview: {
    size: [1920, 1080],
    scenes: [
      { clip: 'home', from: 0, to: 4.5, titles: [[0, 'Your whole|semester, in|*one app.*']] },
      { clip: 'schedule', from: 0.9, to: 5.7, titles: [[0, 'Day, week|or *month.*']] },
      { clip: 'cancel', from: 0.4, to: 4.7, cam: [[0, 1.75, 560]], titles: [[0, 'Class cancelled?|*One tap.*']] },
      { clip: 'board', from: 0.4, to: 5.0, titles: [[0, 'Drag it|to *Done.*']] },
      { clip: 'cpa', from: 0.6, to: 6.1, titles: [[0, 'Know the mark|*you need.*']] },
      { clip: 'group_chat', from: 0.5, to: 6.6, cam: [[0, 1.75, 250], [0.9, 1.75, 590]], sounds: [[1.8, typing, 1.4], [4.45, reply], [5.25, reply]], titles: [[0, 'Your class,|in *one chat.*']] },
      { clip: 'pc_tour', from: 1.4, to: 5.2, sounds: [[2.1, typing, 0.8]], titles: [[0, 'And on your *PC.*']] },
    ],
  },
  sync: {
    size: [1920, 1080],
    scenes: [
      { clip: 'add', from: 0.6, to: 4.9, sounds: [[1.7, typing, 1.2]], titles: [[0, 'Add it on|your *phone.*']] },
      { clip: 'add', from: 7.2, to: 9.8, cut: true, cam: [[7.2, 1.75, 600], [8.1, 1.75, 300]], sounds: [[8.3, reply]] },
      { clip: 'pc_board', from: 0.4, to: 4.2, sounds: [[1.25, reply]], titles: [[0, "It's on *your PC.*"]] },
      { clip: 'pc_tour', from: 1.0, to: 5.2, cut: true, sounds: [[2.1, typing, 0.8]], titles: [[0, 'Jump anywhere with *Ctrl K.*']] },
      { clip: 'focus', from: 0.3, to: 3.3, cam: [[0, 1.75, 520]], titles: [[0, 'No internet?|*Keep going.*']] },
    ],
  },
  timetable: {
    size: [1080, 1920],
    scenes: [
      { clip: 'home', from: 0, to: 3.0, cam: [[0, 2.2, 230]], titles: [[0, "When's my|*next class?*"]] },
      { clip: 'schedule', from: 1.0, to: 5.7, titles: [[0, 'Day, week|or *month.*']] },
      { clip: 'cancel', from: 0.4, to: 4.7, cam: [[0, 2.0, 560]], titles: [[0, 'Class cancelled?|*One tap.*']] },
    ],
  },
  grades: {
    size: [1080, 1920],
    scenes: [
      { clip: 'grades', from: 0.6, to: 7.2, cam: [[0, 1.8, 250], [4.2, 2.1, 540]], titles: [[0, 'What do I need|on the *final?*']] },
      { clip: 'cpa', from: 0.6, to: 6.1, cam: [[0, 1.8, 250], [1.6, 2.2, 250]], titles: [[0, 'Set your|*target.*']] },
      { clip: 'focus', from: 0.3, to: 3.3, cam: [[0, 1.8, 480]], titles: [[0, 'Then go|*get it.*']] },
    ],
  },
  groups: {
    size: [1080, 1920],
    scenes: [
      { clip: 'group_copy', from: 0.2, to: 4.2, cam: [[0, 1.8, 250], [2.0, 1.8, 590]], sounds: [[2.1, reply]], titles: [[0, 'One timetable|for *everyone.*'], [2.0, 'Yours in|*one tap.*']] },
      { clip: 'group_chat', from: 1.2, to: 6.6, cam: [[0, 1.8, 600]], sounds: [[1.8, typing, 1.4], [4.45, reply], [5.25, reply]], titles: [[0, 'Plan it|in the *chat.*']] },
      { clip: 'group_events', from: 0.3, to: 2.3, cam: [[0, 1.8, 480]], titles: [[0, 'Share every|*exam date.*']] },
      { clip: 'group_rank', from: 0.5, to: 2.9, titles: [[0, 'See who|*studies most.*']] },
    ],
  },
};

const SLIDE = 0.45, END = 3.2;
const device = { phone: { w: 780, h: 1688, unit: 2, away: 2300 }, pc: { w: 1920, h: 1200, unit: 1, away: -2300 } };
const r = (n) => Math.round(n * 1000) / 1000;
const js = JSON.stringify;
const kind = (scene) => (scene.clip.startsWith('pc_') ? 'pc' : 'phone');

for (const [name, { size: [W, H], scenes }] of Object.entries(videos)) {
  const dir = join(out, name), tall = H > W;
  mkdirSync(join(dir, 'assets/fonts'), { recursive: true });
  const asset = (from, to) => (copyFileSync(from, join(dir, 'assets', to)), `assets/${to}`);
  for (const f of ['geist', 'instrument-serif-italic']) asset(join(site, `fonts/${f}.woff2`), `fonts/${f}.woff2`);
  asset(join(site, 'icon-512.png'), 'icon.png');

  const screens = { phone: [], pc: [] }, titles = [], sounds = [], tl = [];
  const [midX, midY] = tall ? [540, 960] : [1400, 540];
  const poseAt = (dev, [, zoom, middle]) => {
    const { w, unit } = device[dev], scale = zoom / unit;
    return dev === 'pc'
      ? { x: r((W - w * scale) / 2), y: 230, scale: r(scale) }
      : { x: r(midX - (w * scale) / 2), y: r(midY - middle * zoom), scale: r(scale) };
  };
  const tween = (id, from, to, t, how) => tl.push(`tl.fromTo('${id}', ${js(from)}, ${js({ ...to, ...how })}, ${r(t)});`);
  const later = (duration, ease) => ({ duration, ease, immediateRender: false });
  const play = (t, file, volume, seconds) => sounds.push({ t, file, volume, seconds });

  let now = 0, shown = null, pose;
  scenes.forEach((s, i) => {
    const dev = kind(s), next = scenes[i + 1], length = s.to - s.from;
    const { seconds, taps } = JSON.parse(readFileSync(join(clips, `${s.clip}.json`), 'utf8'));
    // The old screen stays under the new one while that slides in.
    const tail = next?.cut ? 0 : SLIDE;
    if (s.to + tail > seconds + 0.001) throw new Error(`${name}: ${s.clip} lasts ${r(seconds)} s, needs ${r(s.to + tail)}`);
    const time = (t) => now + Math.max(0, t - s.from);
    const file = asset(join(clips, `${s.clip}.mp4`), `${s.clip}.mp4`);
    screens[dev].push(`<div class="screen" id="screen${i}"><video id="video${i}" class="clip" src="${file}" muted playsinline data-start="${r(now)}" data-duration="${r(length + tail)}" data-media-start="${s.from}" data-track-index="${10 + (i % 2)}"></video></div>`);

    // Camera
    const cams = (s.cam ?? [[0, dev === 'pc' ? 0.96 : tall ? 1.8 : 1.75, 250]]).map((c) => [time(c[0]), poseAt(dev, c)]);
    const first = cams[0][1];
    if (!shown) tl.push(`tl.set('#${dev}', ${js(first)}, 0);`);
    else if (dev !== shown) {
      tween(`#${shown}`, { x: pose.x }, { x: device[shown].away }, now - 0.1, later(0.45, 'power3.in'));
      tl.push(`tl.set('#${dev}', ${js({ ...first, x: device[dev].away })}, ${r(now - 0.02)});`);
      tween(`#${dev}`, { x: device[dev].away }, { x: first.x }, now + 0.1, later(0.7, 'expo.out'));
      play(now, 'whoosh-short', 0.25, 0.55);
    } else {
      if (!s.cut) tween(`#screen${i}`, { x: device[dev].w }, { x: 0 }, now, { duration: SLIDE, ease: 'power4.out' });
      if (js(first) !== js(pose)) tween(`#${dev}`, pose, first, now, later(0.6, 'power2.inOut'));
    }
    pose = first;
    for (const [t, to] of cams.slice(1)) {
      tween(`#${dev}`, pose, to, t, later(0.6, 'power2.inOut'));
      pose = to;
    }
    shown = dev;

    // Words
    (s.titles ?? []).forEach(([t, text], j) => {
      const id = `title${i}-${j}`, start = time(t), after = s.titles[j + 1];
      const end = after ? time(after[0]) : now + length + (next && !next.titles ? next.to - next.from : 0);
      const words = text.match(/\*[^*]+\*|\||[^\s|*]+/g)
        .map((w) => (w === '|' ? '<br>' : `<span>${w.replace(/^\*(.+)\*$/, '<i>$1</i>')}</span>`)).join(' ');
      titles.push(`<h1 id="${id}" class="clip title ${dev}" data-start="${r(start)}" data-duration="${r(end - start)}" data-track-index="20">${words}</h1>`);
      const clear = { opacity: 1, filter: 'blur(0px)' }, gone = { opacity: 0, filter: 'blur(8px)' };
      // The first one is the hook: there from frame 0.
      if (start > 0) tween(`#${id} span`, gone, clear, start + 0.12, { duration: 0.18, stagger: 0.07, ease: 'power2.out' });
      tween(`#${id} span`, clear, gone, end - 0.15, later(0.14, 'none'));
    });

    // Sound
    for (const t of taps) if (t >= s.from && t < s.to) play(time(t), 'click-soft', 0.7, 0.36);
    for (const [t, f, d = 0.7] of s.sounds ?? []) play(time(t), f, 0.35, d);
    now += length;
  });

  // End card: the device drops into the mark
  const mid = tall ? 640 : 330, { w, h } = device[shown];
  tween(`#${shown}`, pose, { x: r(W / 2 - w * 0.06), y: r(mid - h * 0.06), scale: 0.12 }, now, later(0.42, 'power3.in'));
  tween(`#${shown}`, { opacity: 1 }, { opacity: 0 }, now + 0.36, later(0.08, 'none'));
  if (tall) tween('#shade', { opacity: 1 }, { opacity: 0 }, now + 0.1, later(0.4, 'power2.inOut'));
  else tween('#glow', { x: 0 }, { x: W / 2 - midX }, now, { duration: 0.8, ease: 'power2.inOut' });
  tween('#icon', { scale: 0.35, opacity: 0 }, { scale: 1, opacity: 1 }, now + 0.38, { duration: 0.6, ease: 'expo.out' });
  tween('#name', { clipPath: 'inset(-10% 100% -10% 0%)' }, { clipPath: 'inset(-10% -5% -10% 0%)' }, now + 0.55, { duration: 0.5, ease: 'power3.out' });
  tween('#free', { opacity: 0 }, { opacity: 1 }, now + 0.85, { duration: 0.25 });
  tween('#link', { scale: 0.85, opacity: 0 }, { scale: 1, opacity: 1 }, now + 1, { duration: 0.4, ease: 'back.out(1.4)' });
  play(now, 'whoosh-short', 0.3, 0.55);
  play(now + 1, 'pop', 0.4, 0.7);
  const total = r(now + END);

  const audio = sounds.map(({ t, file, volume, seconds }, i) =>
    `<audio id="sound${i}" class="clip" src="${asset(join(sfx, `${file}.mp3`), `${file}.mp3`)}" data-start="${r(t)}" data-duration="${seconds}" data-volume="${volume}" data-track-index="${30 + (i % 4)}"></audio>`);
  const frame = (dev) => screens[dev].length
    ? `<div id="${dev}" class="device" data-layout-allow-overflow><div class="glass">\n${screens[dev].join('\n')}\n</div></div>` : '';
  const waiting = scenes.map(kind).find((d) => d !== kind(scenes[0]));
  if (waiting) tl.unshift(`tl.set('#${waiting}', { x: ${device[waiting].away} }, 0);`);

  writeFileSync(join(dir, 'index.html'), `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>UOMPer: ${name}</title>
<script src="https://cdn.jsdelivr.net/npm/gsap@3.15.0/dist/gsap.min.js"></script>
<style>
@font-face { font-family: Geist; src: url(assets/fonts/geist.woff2) format('woff2'); font-weight: 100 900; }
@font-face { font-family: 'Instrument Serif'; src: url(assets/fonts/instrument-serif-italic.woff2) format('woff2'); font-style: italic; }
* { margin: 0; box-sizing: border-box; }
body { width: ${W}px; height: ${H}px; overflow: hidden; background: #05060d; }
#root { position: absolute; inset: 0; overflow: hidden; color: #eef1ff; font-family: Geist, sans-serif; }
#glow { position: absolute; left: ${midX - 1000}px; top: ${tall ? 190 : -350}px; width: 2000px; height: 2000px;
  background: radial-gradient(closest-side, #18307a 0%, #0b1230 48%, #0b123000 100%); }
.device { position: absolute; left: 0; top: 0; transform-origin: 0 0; }
.glass { position: absolute; inset: 0; overflow: hidden; }
#phone { width: 780px; height: 1688px; box-shadow: 0 0 0 16px #0c0e18, 0 0 0 19px #39415f, 0 60px 140px 20px #000a; }
#phone, #phone .glass { border-radius: 92px; background: #f4f4f6; }
#pc { width: 1920px; height: 1200px; box-shadow: 0 0 0 2px #39415f, 0 40px 140px 20px #000a; }
#pc, #pc .glass { border-radius: 20px; background: #191918; }
.screen { position: absolute; inset: 0; }
.screen video { width: 100%; height: 100%; display: block; }
.title { position: absolute; z-index: 5; font-weight: 600; letter-spacing: -0.04em; line-height: 1.04; white-space: nowrap;
  ${tall ? 'left: 60px; right: 60px; top: 262px; text-align: center; font-size: 98px;' : 'left: 110px; top: 540px; width: 930px; translate: 0 -50%; font-size: 106px;'} }
${tall ? '' : '.title.pc { left: 0; width: 100%; top: 118px; text-align: center; font-size: 88px; }'}
.title span { display: inline-block; }
i { font: italic 400 1.12em/0.9 'Instrument Serif', serif; letter-spacing: -0.02em; color: #22d3ff; }
#shade { position: absolute; z-index: 4; left: 0; right: 0; top: 0; height: 540px; background: linear-gradient(#05060d 0%, #05060d 86%, #05060d00 100%); }
#end { position: absolute; z-index: 6; inset: 0; }
#end > * { position: absolute; left: 0; right: 0; margin: 0 auto; text-align: center; }
#icon { top: ${mid - 130}px; width: 260px; height: 260px; border-radius: 60px; overflow: hidden; }
#icon img { width: 272px; height: 272px; margin: -6px; display: block; }
#name { top: ${mid + 160}px; width: 640px; font-size: 128px; font-weight: 600; letter-spacing: -0.045em; line-height: 1.1; }
#free { top: ${mid + 322}px; font-size: 40px; color: #c3cbea; }
#link { top: ${mid + 412}px; width: 480px; height: 96px; line-height: 96px; border-radius: 48px; background: #2962ff; font-size: 42px; font-weight: 600; }
</style>
</head>
<body>
<div id="root" data-composition-id="${name}" data-start="0" data-duration="${total}" data-width="${W}" data-height="${H}" data-fps="30">
<div id="glow" data-layout-allow-overflow></div>
${frame('phone')}
${frame('pc')}
${tall ? '<div id="shade"></div>' : ''}
${titles.join('\n')}
<div id="end" class="clip" data-start="${r(now)}" data-duration="${END}" data-track-index="21">
<div id="icon"><img src="assets/icon.png" alt=""></div>
<div id="name">UOMPer</div>
<div id="free">Free for Android and Windows</div>
<div id="link">uomper.pages.dev</div>
</div>
${audio.join('\n')}
</div>
<script>
const tl = gsap.timeline({ paused: true });
${tl.join('\n')}
window.__timelines = window.__timelines || {};
window.__timelines['${name}'] = tl;
</script>
</body>
</html>
`);
  console.log(name, `${total} s`);
}
