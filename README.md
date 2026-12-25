# UOMPer 🎓

A companion app for University of Mauritius students — timetable, deadlines, grades, files, focus
timer and study groups — on Android and Windows, synced through one account.

🌐 **Website: [uomper.pages.dev](https://uomper.pages.dev)** · 🎬 **[Watch it working](https://uomper.pages.dev/#videos)**

## ⬇️ Download

Grab the latest build from the [**website**](https://uomper.pages.dev/#download) or from [**Releases**](https://github.com/TusharDwarka/UOMPerApp/releases/latest):

- **Android** (phones and tablets) — `UOMPer-v3.9-android.apk`. Open it on your phone and allow "install unknown apps" when asked.
  If Android offers to scan the app, that's Google Play Protect checking an app it hasn't seen: tap *Scan app* and
  install if it passes.
- **Windows** — `UOMPer-v3.9-windows-setup.exe`. Run it: UOMPer installs like any app (no admin needed), shows up in
  the Start menu and Windows search, can add a desktop icon, and uninstalls from *Settings → Apps*. Newer setups update
  it in place. Windows SmartScreen may warn because the app isn't signed: *More info → Run anyway*.
  Used the zip before? Run the setup, then delete the old folder: your data is kept.
  Prefer no installer? `UOMPer-v3.9-windows.zip` still works: unzip anywhere and run `uom_per_app.exe`.

### What's new in v3.9

- **Every account keeps its own data.** Switching accounts on one device can't mix, overwrite or upload someone else's
  data any more, even when it happens offline or in the middle of a sync.
- **Settings from two devices merge.** Grades, home layout, focus and course settings sync separately, so changing one on
  the PC no longer undoes another from the phone.
- **Delete your account** from *Settings → Delete account*: login, synced data, group messages and the data on your devices.
- **Buttons stay reachable while typing.** With the keyboard open, a note's Save button could slide under the phone's
  status bar, where it couldn't be tapped.
- **Safer study groups.** Report a message, person or group, block someone, and stricter server rules on who can read and
  change what.
- **Notes save as you type on phones too.** Closing the sheet used to lose the text.
- **Copying a group's timetable** is one step now: all classes or none, instead of one by one.
- Errors are written in plain words, UOMPer asks for notifications only once you're signed in, and
  [privacy](https://uomper.pages.dev/privacy), [terms](https://uomper.pages.dev/terms) and
  [account deletion](https://uomper.pages.dev/delete-account) have their own pages.

### What was new in v3.8

- **Your files stay yours.** If someone else signs in to UOMPer on your phone, tablet or PC, they no longer see your
  Files folders, attached files, focus history or study-group reminders. Sign back in and they're all there again.
- **Safer data on Windows.** The app's data moved from Documents into its own AppData folder, so OneDrive can't make
  conflicting copies of it. Your data is copied over on first launch, and the old copy stays in Documents as a backup.
  Once v3.8 shows your data, you can delete `default.isar`, `default.isar-lck` and any `default-*.isar` files from Documents.

### What was new in v3.7

- **Tablets get their own layout.** Turned sideways, Schedule, Hub, Notes, Grades, Focus, Groups and Settings show two
  panes side by side, Home splits into two columns, and Schedule opens on the week. Held upright, content stays
  centred instead of stretching edge to edge.
- **More ready-made timetables**: course reps can now publish their course's timetable, so it's no longer only one
  programme. Want to be the rep for yours? Copy *Your user ID* from Settings and send it to the admin.
- **Notes on tablets** open next to the list and save as you type.

### What was new in v3.6

- **Start without a timetable**: *Skip for now* on first launch, then *Add timetable* from Home or Settings.
- **Ready-made timetables**: pick your programme's timetable instead of scanning one; corrections reach you by
  themselves.
- **Sync catches up on its own**, ended modules are hidden from module pickers, and Windows has an installer.
- **The bus timetable is gone.** On Android, remove the old bus widget from your home screen.

### Moving from v3.4 or earlier (Android)

v3.5 has a new app ID and signing key, so it installs **as a second app** next to the old one.

1. In the old app, open **Settings**. Guests: tap **Create account** first, or your data can't be moved.
2. Go online, tap **Sync now** and wait for **Synced**.
3. Install the latest version (v3.9) and sign in with the same account.
4. Check your data, then uninstall the old app. Add your home-screen widgets again.

Attached files, Focus timer history, home layout and theme stay in the old app, so save any files you need first.

## 📸 Screenshots

| Home | Day | Week | Month |
|:---:|:---:|:---:|:---:|
| ![Home](docs/screenshots/dashboard.png) | ![Day view](docs/screenshots/schedule_day.png) | ![Week grid](docs/screenshots/schedule_week.png) | ![Month calendar](docs/screenshots/schedule_month.png) |

| Grades & CPA | How it's marked | Activity | Board |
|:---:|:---:|:---:|:---:|
| ![Grades and CPA](docs/screenshots/grades.png) | ![Module assessment breakdown](docs/screenshots/module_marks.png) | ![Activity heatmap on Home](docs/screenshots/activity.png) | ![Board](docs/screenshots/board.png) |


| Windows |
|:---:|
| ![The Windows app: sidebar and Home](docs/screenshots/windows.png) |

<sub>Rendered from the real screens with demo data: `flutter test tools/readme_screenshots_test.dart --update-goldens`.</sub>

## ✨ Features

### 📅 Schedule
- AI timetable import (photo/PDF), a **ready-made timetable** for your programme (kept up to date for you), or build it
  by hand. No timetable yet? *Skip for now* and add one later. Week-aware classes, one-off classes.
- **Day, Week and Month views**: the day timeline, a Mon–Fri grid of the whole week, and a month calendar (tap a day to open it).
- Day view with correct hour alignment, early/late classes, side-by-side overlapping classes and a live "now" line.
- Tap a class for homework, a reminder and **Join Meet/Teams/Zoom** (paste a link on any class or event).
- **Lecturer cancelled it?** Mark that one class as cancelled — it's crossed out and skipped by reminders, "next class" and
  the widget, on all your devices. Undo from the same sheet.

### 🗓 Academic Hub
- Calendar with **per-event colours** and **multi-day (spanning) events** drawn as continuous bars; finished items turn **green with a tick**.
- **Remind me**: 1 hour / 1–3 days / 1 week before, or any custom time — several per item.
- **Share** an item as a message (WhatsApp…) or post it straight to a study group's calendar.
- Every new task asks **which module it's for** (or *Personal*). Ended modules are tucked behind *Show ended*.
- Day agenda (classes + events), 14-day "coming up" strip.

### ✅ Board (Kanban)
- To Do → In Progress → Done. Drag between columns (PC) or long-press onto a column tab (phone).
- No accidental swipe-to-delete; every delete asks first and offers **Undo**.
- Priority, filters, time spent per task (from Focus), finished items auto-clear after 7/14/30 days.

### 🎓 Grades & modules
- **Grade holder** per year/semester with letter grades, credits and **CPA**.
- **How each module is marked**: add its tests, assignments, class activities and final exam with their weights
  (or pick a template like *2 tests · assignment · exam*), then fill in results as they come back. You see the average so
  far, what you need on the rest for a pass / C / B / A, and the final mark works itself out and goes into your CPA.
- **CPA across every year** (Y1–Y5) with per-year averages and an "on track for" CPA from results so far.
- **CPA calculator**: unfinished modules start on their average so far; try "what if" marks, plan later semesters and
  see the average you need for a target CPA.
- **End a module early** (final test done): two confirmations, confetti, and its classes leave the timetable straight away.
- **Resits**: mark a module for resit, add the resit date (goes to the Hub with reminders); the resit mark replaces the first.

### 🏖 End of semester → holiday mode
- Ending the semester saves your modules to Grades and switches to **holiday mode**: no classes, but calendar, board,
  notes, focus and groups keep working. **Start next semester** when you're ready.

### 🔥 Activity
- A GitHub-style heatmap on Home (in the app's blue): tasks finished, notes written and focus time, with your streak.
  Turn it on/off or move it with *Customise home*.

### 🖨 Print & export
- Task report PDF: pick types, board columns, dates; optional month calendar pages.
- Printable planners: lined / dotted / grid note paper, month calendar, week planner with your classes.
- Built-in PDF viewer for your files.

### 📁 Files
- Module folders + your own folders, with **custom sections** (add / rename / delete). Move, rename, search.
- Saving a shared file, sorting the inbox or moving a file uses one sheet with **folder and section dropdowns** (deleted folders stay hidden).

### 📝 Notes
- Colourful notes with headings, **bold**, bullet lists and tickable checklists; pinning.

### ⏱ Focus
- Pomodoro timer with daily goal, streak and the weekly productivity chart.
- Link a session to a board task, long break every few sessions, and a break reminder after too much continuous focus.

### 👥 Groups
- Join your cohort (public list by programme, year Y1–Y5 and semester S1/S2, or private join code).
- Shared timetable & events managed by **leaders**, group chat with announcements, live "next class" countdown,
  per-member "remind me X min before", and a weekly **focus leaderboard**.
- Shared events carry a **suggested reminder** (e.g. 3 days before); each member can keep it, turn it off or pick their own,
  and gets a heads-up when a new event is posted.

### 🔐 Accounts & sync
- Email/password sign-in (or guest, upgradable later without losing data).
- Everything personal syncs live between phone and PC, and catches up by itself when you reopen the app or get back
  online. The app works offline.

### 🗂 Ready-made timetables (admin)
- The admin account (set in `PresetService.adminUid` and `firestore.rules`) gets *Settings → Manage ready-made
  timetables*: publish your own timetable as a preset, then edit your timetable and press *Update* — everyone who picked
  it gets the change. Only that account can write `presets/` (enforced by the rules).

## 🔧 One-time Firebase setup

1. Firebase console → **Authentication** → enable **Email/Password** and **Anonymous**.
2. **Firestore Database** → create the database (production mode).
3. Deploy the security rules in this repo:
   ```bash
   npm i -g firebase-tools
   firebase login
   firebase deploy --only firestore:rules
   ```
   Without the rules deployed, Groups and ready-made timetables will get "permission denied".

## 🚀 Getting started

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # after changing Isar models
flutter run                 # phone
flutter run -d windows      # PC
flutter test                # logic + layout/overflow tests
```

Release APKs are signed with a private key that isn't in the repo. To build one, create your own keystore and an
`android/key.properties` with `storeFile`, `storePassword`, `keyAlias` and `keyPassword`.

Play Store texts, forms and checklist: [`docs/play-store.md`](docs/play-store.md). The bundle for it is `flutter build appbundle --release`.

Windows installer ([Inno Setup 6](https://jrsoftware.org/isinfo.php), `winget install JRSoftware.InnoSetup`):

```bash
flutter build windows --release
# ISCC.exe lives in %LOCALAPPDATA%/Programs/Inno Setup 6/
ISCC.exe /DAppVersion=3.9.0 windows/installer/uomper.iss
# → build/installer/UOMPer-v3.9-windows-setup.exe
```

Security rules have their own tests, run against the local Firestore emulator (`tools/rules_test/`). To try the app
without touching the real database, start the emulators and run
`flutter run --dart-define=FIREBASE_EMULATOR=10.0.2.2` (debug builds only).

### Ad videos

The videos on the website are filmed from the real screens with demo data, so they can be redone after a change:

```bash
OUT=clips flutter test --no-pub tools/ad_footage_test.dart    # films the screens (needs ffmpeg)
node tools/ad_videos.mjs clips ads <sound effects folder>     # builds five HyperFrames projects
npx hyperframes render ads/overview -o overview.mp4           # once per video
```

## 🛠 Tech stack
Flutter · Provider · Isar (local DB) · Firebase Auth + Cloud Firestore (sync & groups) · Gemini (timetable import)

## 🌐 Website

The landing page is in [`website/`](website/): static HTML/CSS/JS with no build step. It's hosted on Cloudflare Pages
at [uomper.pages.dev](https://uomper.pages.dev). Download buttons pick up the newest GitHub release automatically,
so publishing a release doesn't need a redeploy. To publish changes to the site itself:

```bash
npx wrangler@4 pages deploy website --project-name uomper --branch main
```

Pushing to GitHub does **not** redeploy the site.
