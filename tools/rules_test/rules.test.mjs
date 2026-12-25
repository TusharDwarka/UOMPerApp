// Checks firestore.rules on the Firestore emulator (needs Java and the Firebase CLI):
//   cd tools/rules_test && npm install && npm test
import { readFileSync } from 'node:fs';
import { after, before, beforeEach, test } from 'node:test';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import {
  addDoc, arrayUnion, collection, deleteDoc, deleteField, doc, getDoc, getDocs, limit, orderBy, query,
  serverTimestamp, setDoc, Timestamp, updateDoc, where, writeBatch,
} from 'firebase/firestore';

let env;
const user = (uid, provider = 'password') =>
  env.authenticatedContext(uid, { firebase: { sign_in_provider: provider } }).firestore();
const ADMIN = 'JEijP9lVNNPAnnVzwRKIO6USl2S2';

const group = (ownerId, over = {}) => ({
  name: 'DS Y2', nameLower: 'ds y2', description: '', programme: 'Data Science', year: 2, semester: 1,
  isPublic: true, ownerId, membersCanPost: false, colorValue: 4280902399, ...over,
});
const member = (role = 'member', over = {}) => ({ displayName: 'Someone', role, joinedAt: serverTimestamp(), ...over });
const message = (uid, over = {}) => ({
  text: 'hi', senderId: uid, senderName: 'Someone', createdAt: serverTimestamp(), kind: 'text', ...over,
});
const session = (uid, over = {}) => ({
  subject: 'Maths', day: 'Monday', startTime: '09:00', endTime: '10:00', room: '', meetingLink: null,
  createdByName: 'Someone', createdBy: uid, ...over,
});
const event = (uid, over = {}) => ({
  title: 'Exam', type: 'Exam', start: Timestamp.now(), end: null, room: '', meetingLink: null, colorValue: null,
  createdByName: 'Someone', notes: null, remindBefore: [4320], createdBy: uid, ...over,
});

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-uomper',
    firestore: { rules: readFileSync(new URL('../../firestore.rules', import.meta.url), 'utf8') },
  });
});
after(() => env.cleanup());

// pub: public group of owner, with leader lee and members mia and max.
// prv: private group of owner with only the owner in it.
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'groups/pub'), { ...group('owner'), joinCode: 'PUB234', createdAt: Timestamp.now() });
    await setDoc(doc(db, 'groups/prv'), { ...group('owner', { isPublic: false }), joinCode: 'PRV234', createdAt: Timestamp.now() });
    await setDoc(doc(db, 'joinCodes/PRV234'), { groupId: 'prv', ownerId: 'owner' });
    for (const [g, u, r] of [['pub', 'owner', 'leader'], ['pub', 'lee', 'leader'], ['pub', 'mia', 'member'], ['pub', 'max', 'member'], ['prv', 'owner', 'leader']]) {
      await setDoc(doc(db, `groups/${g}/members/${u}`), member(r));
    }
    await setDoc(doc(db, 'groups/pub/messages/m1'), message('mia'));
    await setDoc(doc(db, 'groups/prv/messages/m1'), message('owner'));
    await setDoc(doc(db, 'groups/pub/events/e1'), event('owner'));
    await setDoc(doc(db, 'groups/pub/events/e1/done/mia'), { name: 'Mia', at: Timestamp.now() });
    await setDoc(doc(db, 'groups/pub/sessions/s1'), session('owner'));
    await setDoc(doc(db, 'users/mia'), { displayName: 'Mia', groupIds: ['pub'] });
    await setDoc(doc(db, 'users/mia/notes/n1'), { content: 'private' });
    await setDoc(doc(db, 'presetEditors/rep'), {});
    await setDoc(doc(db, 'presets/p1'), { ownerUid: 'rep', name: 'DS', sessions: [], updatedAt: '2026' });
  });
});

test('personal data: only the account itself', async () => {
  const mia = user('mia'), max = user('max');
  await assertSucceeds(getDoc(doc(mia, 'users/mia/notes/n1')));
  await assertSucceeds(setDoc(doc(mia, 'users/mia/settings/app_settings'), { a: 1 }, { merge: true }));
  await assertSucceeds(setDoc(doc(user('g1', 'anonymous'), 'users/g1/notes/n'), { content: 'guest' }));
  for (const db of [max, user('owner'), user(ADMIN), env.unauthenticatedContext().firestore()]) {
    await assertFails(getDoc(doc(db, 'users/mia')));
    await assertFails(getDoc(doc(db, 'users/mia/notes/n1')));
    await assertFails(getDocs(collection(db, 'users/mia/notes')));
    await assertFails(setDoc(doc(db, 'users/mia/notes/n2'), { content: 'x' }));
    await assertFails(deleteDoc(doc(db, 'users/mia/notes/n1')));
  }
  await assertFails(getDocs(collection(max, 'users')));
});

test('what v3.8 and v3.9 write is allowed', async () => {
  // Create a group (sequentially, like the app).
  const ann = user('ann');
  await assertSucceeds(setDoc(doc(ann, 'groups/new'), { ...group('ann', { isPublic: false }), joinCode: 'NEW234', createdAt: serverTimestamp() }));
  await assertSucceeds(setDoc(doc(ann, 'groups/new/members/ann'), member('leader')));
  await assertSucceeds(setDoc(doc(ann, 'joinCodes/NEW234'), { groupId: 'new', ownerId: 'ann' }));
  await assertSucceeds(setDoc(doc(ann, 'users/ann'), { groupIds: arrayUnion('new') }, { merge: true }));
  await assertSucceeds(updateDoc(doc(ann, 'groups/new'), group('ann', { name: 'Renamed', isPublic: false })));
  // Join by code and from Discover.
  const bob = user('bob');
  await assertSucceeds(getDoc(doc(bob, 'joinCodes/NEW234')));
  await assertSucceeds(getDoc(doc(bob, 'groups/new/members/bob')));
  await assertSucceeds(setDoc(doc(bob, 'groups/new/members/bob'), member('member', { code: 'NEW234' })));
  await assertSucceeds(getDoc(doc(bob, 'groups/new')));
  await assertSucceeds(getDocs(query(collection(bob, 'groups'), where('isPublic', '==', true), limit(100))));
  await assertSucceeds(getDocs(collection(bob, 'groups/pub/members')));
  await assertSucceeds(setDoc(doc(bob, 'groups/pub/members/bob'), member()));
  await assertSucceeds(setDoc(doc(bob, 'groups/pub/members/bob'), member())); // v3.8: tapping Join again
  // Weekly stats, privacy.
  const stats = { week: '2026-12-21', focusMinutes: 50, tasksDone: 3, streak: 2 };
  await assertSucceeds(updateDoc(doc(bob, 'groups/pub/members/bob'), { displayName: 'Bob', stats }));
  await assertSucceeds(updateDoc(doc(bob, 'groups/pub/members/bob'), { rankVisibility: 'hidden', stats: deleteField() }));
  await assertSucceeds(updateDoc(doc(bob, 'groups/pub/members/bob'), { displayName: 'Bob', stats: deleteField() }));
  // Chat, timetable, events, ticking off.
  await assertSucceeds(addDoc(collection(bob, 'groups/pub/messages'), message('bob')));
  await assertSucceeds(getDocs(query(collection(bob, 'groups/pub/messages'), orderBy('createdAt', 'desc'), limit(150))));
  const lee = user('lee');
  await assertSucceeds(addDoc(collection(lee, 'groups/pub/messages'), message('lee', { kind: 'announcement' })));
  await assertSucceeds(addDoc(collection(lee, 'groups/pub/sessions'), session('lee')));
  await assertSucceeds(setDoc(doc(lee, 'groups/pub/sessions/s1'), session('lee', { createdByName: 'Owner' })));
  await assertSucceeds(addDoc(collection(lee, 'groups/pub/events'), event('lee', { end: Timestamp.now(), colorValue: 4280902399 })));
  await assertSucceeds(setDoc(doc(bob, 'groups/pub/events/e1/done/bob'), { name: 'Bob', at: serverTimestamp() }));
  await assertSucceeds(deleteDoc(doc(bob, 'groups/pub/events/e1/done/bob')));
  // Roles and leaving.
  await assertSucceeds(updateDoc(doc(lee, 'groups/pub/members/mia'), { role: 'leader' }));
  await assertSucceeds(deleteDoc(doc(lee, 'groups/pub/members/max')));
  await assertSucceeds(deleteDoc(doc(bob, 'groups/pub/members/bob')));
  // Block someone, report something.
  await assertSucceeds(setDoc(doc(bob, 'users/bob'), { blocked: { mia: 'Mia' } }, { merge: true }));
  const report = { groupId: 'pub', kind: 'message', reason: 'Spam or scam', targetUid: 'mia', messageId: 'm1', text: 'hi', reporterId: 'bob', createdAt: serverTimestamp() };
  await assertSucceeds(addDoc(collection(bob, 'reports'), report));
  // v3.8 deletes its group in three steps.
  await assertSucceeds(deleteDoc(doc(ann, 'joinCodes/NEW234')));
  await assertSucceeds(deleteDoc(doc(ann, 'groups/new')));
});

test('groups: outsiders and guests', async () => {
  const bob = user('bob'), guest = user('g1', 'anonymous');
  await assertFails(getDoc(doc(bob, 'groups/prv')));
  await assertFails(getDocs(collection(bob, 'groups')));
  await assertFails(getDocs(collection(bob, 'groups/prv/members')));
  for (const c of ['messages', 'sessions', 'events', 'events/e1/done']) await assertFails(getDocs(collection(bob, `groups/pub/${c}`)));
  await assertFails(addDoc(collection(bob, 'groups/pub/messages'), message('bob')));
  await assertFails(setDoc(doc(bob, 'groups/prv/members/bob'), member()));
  await assertFails(setDoc(doc(bob, 'groups/prv/members/bob'), member('member', { code: 'WRONG2' })));
  await assertFails(setDoc(doc(bob, 'groups/pub/members/bob'), member('leader')));
  await assertFails(setDoc(doc(bob, 'groups/pub/members/eve'), member()));
  await assertFails(getDocs(collection(bob, 'joinCodes')));
  await assertFails(setDoc(doc(bob, 'joinCodes/PUB234'), { groupId: 'pub', ownerId: 'bob' }));
  await assertFails(getDoc(doc(guest, 'groups/pub')));
  await assertFails(getDocs(collection(guest, 'groups/pub/members')));
  await assertFails(setDoc(doc(guest, 'groups/pub/members/g1'), member()));
  await assertFails(setDoc(doc(guest, 'groups/x'), { ...group('g1'), joinCode: 'ABC234' }));
});

test('groups: members stay within their role', async () => {
  const mia = user('mia'), lee = user('lee');
  await assertFails(updateDoc(doc(mia, 'groups/pub/members/mia'), { role: 'leader' }));
  await assertFails(updateDoc(doc(mia, 'groups/pub/members/max'), { displayName: 'Fool' }));
  await assertFails(deleteDoc(doc(mia, 'groups/pub/members/max')));
  await assertFails(updateDoc(doc(mia, 'groups/pub'), { name: 'Mine' }));
  await assertFails(addDoc(collection(mia, 'groups/pub/sessions'), session('mia')));
  await assertFails(addDoc(collection(mia, 'groups/pub/messages'), message('mia', { kind: 'announcement' })));
  await assertFails(addDoc(collection(mia, 'groups/pub/messages'), message('max')));
  await assertFails(updateDoc(doc(mia, 'groups/pub/messages/m1'), { text: 'edited' }));
  await assertFails(setDoc(doc(mia, 'groups/pub/events/e1/done/max'), { name: 'Max', at: serverTimestamp() }));
  // Leaders: roles only, never someone's name or stats, never the owner.
  await assertFails(updateDoc(doc(lee, 'groups/pub/members/mia'), { displayName: 'Fool' }));
  await assertFails(updateDoc(doc(lee, 'groups/pub/members/mia'), { role: 'king' }));
  await assertFails(updateDoc(doc(lee, 'groups/pub/members/owner'), { role: 'member' }));
  await assertFails(deleteDoc(doc(lee, 'groups/pub/members/owner')));
  await assertFails(updateDoc(doc(lee, 'groups/pub'), { ownerId: 'lee' }));
  await assertFails(updateDoc(doc(lee, 'groups/pub'), { joinCode: 'LEE234' }));
  await assertFails(deleteDoc(doc(lee, 'groups/pub')));
  await assertFails(deleteDoc(doc(user('owner'), 'groups/pub/members/owner')));
});

test('nothing oversized or malformed gets in', async () => {
  const lee = user('lee'), big = 'x'.repeat(2001);
  const msgs = collection(lee, 'groups/pub/messages');
  for (const bad of [{ text: big }, { text: '' }, { text: 5 }, { senderName: big }, { senderName: null }, { createdAt: Timestamp.fromMillis(4e12) }, { extra: 1 }]) {
    await assertFails(addDoc(msgs, message('lee', bad)));
  }
  for (const bad of [{ subject: 5 }, { subject: big }, { room: { a: 1 } }, { meetingLink: 5 }, { createdBy: 'mia' }, { extra: 1 }]) {
    await assertFails(addDoc(collection(lee, 'groups/pub/sessions'), session('lee', bad)));
  }
  for (const bad of [{ start: 'soon' }, { title: null }, { remindBefore: Array(21).fill(1) }, { notes: 'x'.repeat(10001) }, { createdBy: 'mia' }]) {
    await assertFails(addDoc(collection(lee, 'groups/pub/events'), event('lee', bad)));
  }
  for (const bad of [{ name: '' }, { name: 'x'.repeat(81) }, { description: big }, { isPublic: 'yes' }, { extra: 1 }]) {
    await assertFails(setDoc(doc(lee, 'groups/bad'), { ...group('lee', bad), joinCode: 'BAD234' }));
  }
  const me = doc(lee, 'groups/pub/members/lee');
  for (const bad of [{ focusMinutes: 99999 }, { focusMinutes: -1 }, { tasksDone: 'many' }, { hack: 1 }]) {
    await assertFails(updateDoc(me, { stats: { week: '2026-12-21', focusMinutes: 1, tasksDone: 1, streak: 1, ...bad } }));
  }
});

test('the owner deletes a group with everything in it (v3.9)', async () => {
  const db = user('owner');
  const emptied = async (path, except) => {
    const b = writeBatch(db);
    (await getDocs(collection(db, path))).docs.filter((d) => d.id !== except).forEach((d) => b.delete(d.ref));
    await assertSucceeds(b.commit());
  };
  for (const p of ['events/e1/done', 'events', 'sessions', 'messages']) await emptied(`groups/pub/${p}`);
  await emptied('groups/pub/members', 'owner');
  const last = writeBatch(db);
  last.delete(doc(db, 'groups/pub/members/owner'));
  last.delete(doc(db, 'groups/pub'));
  await assertSucceeds(last.commit());
  // Same steps by a leader who isn't the owner: refused.
  const lee = user('lee');
  await env.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'groups/g2'), { ...group('owner'), joinCode: 'G22222' });
    await setDoc(doc(c.firestore(), 'groups/g2/members/lee'), member('leader'));
    await setDoc(doc(c.firestore(), 'groups/g2/members/owner'), member('leader'));
  });
  const hostile = writeBatch(lee);
  hostile.delete(doc(lee, 'groups/g2/members/owner'));
  hostile.delete(doc(lee, 'groups/g2'));
  await assertFails(hostile.commit());
});

test('deleting an account: own messages, ticks and names go', async () => {
  const mia = user('mia');
  const mine = await assertSucceeds(getDocs(query(collection(mia, 'groups/pub/messages'), where('senderId', '==', 'mia'))));
  for (const d of mine.docs) await assertSucceeds(deleteDoc(d.ref));
  await assertSucceeds(deleteDoc(doc(mia, 'groups/pub/events/e1/done/mia')));
  await assertSucceeds(deleteDoc(doc(mia, 'groups/pub/members/mia')));
  await assertSucceeds(deleteDoc(doc(mia, 'users/mia/notes/n1')));
  await assertSucceeds(setDoc(doc(mia, 'users/mia'), { accountDeleted: true }));
  await assertSucceeds(updateDoc(doc(user('owner'), 'groups/pub/sessions/s1'), { createdByName: null }));
});

test('reports: write only, as yourself, about a group you can see', async () => {
  const bob = user('bob');
  const report = (over) => ({
    groupId: 'pub', kind: 'group', reason: 'Spam or scam', targetUid: 'owner', messageId: null, text: '', reporterId: 'bob', createdAt: serverTimestamp(), ...over,
  });
  await assertSucceeds(addDoc(collection(bob, 'reports'), report()));
  await assertFails(addDoc(collection(bob, 'reports'), report({ groupId: 'prv' })));
  await assertFails(addDoc(collection(bob, 'reports'), report({ reporterId: 'mia' })));
  await assertFails(addDoc(collection(bob, 'reports'), report({ text: 'x'.repeat(3000) })));
  await assertFails(getDocs(collection(bob, 'reports')));
  await assertFails(addDoc(collection(user('g1', 'anonymous'), 'reports'), report({ reporterId: 'g1' })));
});

test('ready-made timetables: admin and course reps', async () => {
  const preset = (ownerUid) => ({ ownerUid, name: 'DS Y2', programme: 'DS', year: 2, semester: 1, sessions: [{ subject: 'Maths' }], updatedAt: '2026-12-25T10:00:00.000' });
  await assertSucceeds(getDoc(doc(user('g1', 'anonymous'), 'presets/p1')));
  await assertSucceeds(setDoc(doc(user('rep'), 'presets/p1'), preset('rep')));
  await assertSucceeds(setDoc(doc(user(ADMIN), 'presets/p1'), preset('rep')));
  await assertSucceeds(addDoc(collection(user(ADMIN), 'presets'), preset(ADMIN)));
  await assertFails(setDoc(doc(user('mia'), 'presets/p1'), preset('mia')));
  await assertFails(addDoc(collection(user('rep'), 'presets'), preset('mia')));
  await assertFails(addDoc(collection(user('rep'), 'presets'), { ...preset('rep'), sessions: 'all' }));
  await assertFails(setDoc(doc(user('mia'), 'presetEditors/mia'), {}));
  await assertFails(getDocs(collection(user('rep'), 'presetEditors')));
});
