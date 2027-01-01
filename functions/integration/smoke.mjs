// Smoke test: the triggers deploy and fire on the emulator.
//   cd functions && npm run build && npm run smoke
// Push delivery itself can't happen on the emulator (no FCM credentials),
// so each check looks for the side effect a trigger leaves in Firestore.

import assert from 'node:assert/strict';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore, Timestamp, FieldValue } from 'firebase-admin/firestore';

initializeApp({ projectId: 'demo-rakta-bandhan' });
const db = getFirestore();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitFor(fn, label, timeoutMs = 20000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const v = await fn();
    if (v) return v;
    await sleep(500);
  }
  throw new Error(`timed out waiting for: ${label}`);
}

// 1. Broadcast → onBroadcast stamps a status without contacting FCM locally.
const b = await db.collection('broadcasts').add({ title: 'Test', body: 'Hello', blood_group: 'O+', created_at: FieldValue.serverTimestamp(), status: 'queued' });
const stamped = await waitFor(async () => {
  const d = (await b.get()).data();
  return d.status !== 'queued' ? d : null;
}, 'broadcast status');
assert.equal(stamped.topic, 'bg_Opos');
assert.equal(stamped.status, 'skipped', 'local checks must not send real pushes');
console.log('✔ onBroadcast fired → status', stamped.status, 'topic', stamped.topic);

// 2. A donor with a (dead) token near a new request → onRequestCreated fans
//    out, FCM rejects the fake token, and the token is left alone or removed
//    without crashing. We verify the function ran by its log-free side
//    effect: the function must not throw, so the request stays intact.
await db.doc('donors/d1').set({
  name: 'Donor', blood_group: 'O+', is_available: true, is_banned: false, active_request_id: null,
  lat: 13.08, lng: 80.27, geohash: 'tf2ez0000', fcm_token: 'fake-token', urgent_alerts: true,
});
const req = await db.collection('requests').add({
  requester_uid: 'r1', requester_name: 'R', blood_group: 'A+', units_needed: 1, urgency: 'urgent',
  location_label: 'Apollo Hospital, Greams Road', lat: 13.06, lng: 80.25, geohash: 'tf2ez1111', status: 'open',
  created_at: FieldValue.serverTimestamp(), expires_at: Timestamp.fromMillis(Date.now() + 3600e3),
});
const created = await waitFor(async () => {
  const d = (await req.get()).data();
  return 'notified_count' in d ? d : null;
}, 'fan-out finished');
assert.equal(created.status, 'open');
assert.equal(created.notified_count, 0, 'nothing is sent from the emulator');
assert.equal(created.expires_at.toMillis(), created.created_at.toMillis() + 6 * 3600e3, 'expires_at comes from the server clock');
console.log('✔ onRequestCreated ran: expires_at reset from created_at, notified_count recorded');

// 3. Request update → onRequestUpdated handles a match without throwing.
await req.update({ status: 'matched', matched_donor_id: 'd1', matched_donor_name: 'Donor' });
await sleep(3000);
console.log('✔ onRequestUpdated ran');

// 3b. Two-sided completion → the donor's cooldown starts only at completion.
await db.doc('donors/d1').update({ active_request_id: req.id, is_available: true });
await db.doc('donors_public/d1').set({ is_available: true });
await req.update({ donor_confirmed_at: Timestamp.now() });
await sleep(2500);
let donor = (await db.doc('donors/d1').get()).data();
assert.equal(donor.is_available, true, 'the donor confirming alone must not start the cooldown');
assert.equal(donor.active_request_id, req.id);
await req.update({ requester_confirmed_at: Timestamp.now(), status: 'fulfilled', fulfilled_at: Timestamp.now() });
donor = await waitFor(async () => {
  const d = (await db.doc('donors/d1').get()).data();
  return d.active_request_id === null ? d : null;
}, 'donor completion applied');
assert.equal(donor.is_available, false);
assert.ok(donor.reactivation_scheduled_at.toMillis() > Date.now() + 89 * 86400e3, 'cooldown ~90 days');
assert.equal((await db.doc('donors_public/d1').get()).data().is_available, false);
const history = await db.collection('donation_history').where('request_id', '==', req.id).get();
assert.equal(history.size, 1, 'exactly one donation record');
assert.equal(history.docs[0].id, req.id);
assert.equal(history.docs[0].get('blood_group'), 'O+', 'the record and the certificate name the donor\'s own group, not the patient\'s');
const restEnds = history.docs[0].get('donation_date').toMillis() + 90 * 86400e3;
await waitFor(async () => (await db.doc('donors/d1').get()).get('reactivation_scheduled_at').toMillis() === restEnds, 'rest period from the record time');
console.log('✔ completion applied the donor cooldown once, at completion, timed from the donation record');

// 4. The Impact counter moves server-side only once config/features.server_jobs is on
//    (the free plan has no functions, so until then the app keeps it itself).
const impact = db.doc('public_stats/impact');
assert.equal((await impact.get()).exists, false, 'the earlier completion left the counter alone: server jobs were off');
await db.doc('config/features').set({ server_jobs: true });
const completed = async () => {
  const r = await db.collection('requests').add({
    requester_uid: 'r1', blood_group: 'O+', units_needed: 1, urgency: 'normal', location_label: 'Apollo Hospital', status: 'matched',
    matched_donor_id: 'nobody', donor_confirmed_at: Timestamp.now(), requester_confirmed_at: Timestamp.now(),
    created_at: Timestamp.now(), expires_at: Timestamp.fromMillis(Date.now() + 3600e3),
  });
  await r.update({ status: 'fulfilled', fulfilled_at: Timestamp.now() });
};
await completed();
let counted = await waitFor(async () => (await impact.get()).data(), 'impact counter created');
assert.equal(counted.donations_this_month, 1);
assert.match(counted.month_key, /^\d{4}-\d{2}$/);
await completed();
counted = await waitFor(async () => {
  const d = (await impact.get()).data();
  return d.donations_this_month === 2 ? d : null;
}, 'impact counter incremented');
console.log('✔ onRequestUpdated moves the Impact counter, once per completed donation, when server jobs are on');

// 5. Limits: a third live request, or a sixth in a day, is cancelled before any fan-out.
const raise = (uid, extra = {}) => db.collection('requests').add({
  requester_uid: uid, requester_name: 'L', blood_group: 'O+', units_needed: 1, urgency: 'normal',
  location_label: 'Apollo Hospital', lat: 13.06, lng: 80.25, geohash: 'tf2ez1111', status: 'open',
  created_at: FieldValue.serverTimestamp(), expires_at: Timestamp.fromMillis(Date.now() + 3600e3), ...extra,
});
const settled = (ref) => waitFor(async () => {
  const d = (await ref.get()).data();
  return d.status === 'cancelled' || 'notified_count' in d ? d : null;
}, 'request handled');
const first = await raise('limit-a');
await settled(first);
await settled(await raise('limit-a'));
const third = await settled(await raise('limit-a'));
assert.equal(third.status, 'cancelled');
assert.equal(third.cancel_reason, 'limit');
for (let i = 0; i < 5; i++) {
  await db.collection('requests').add({ requester_uid: 'limit-b', status: 'expired', created_at: Timestamp.fromMillis(Date.now() - (i + 1) * 3600e3) });
}
const sixth = await settled(await raise('limit-b'));
assert.equal(sixth.cancel_reason, 'limit');
assert.equal('notified_count' in sixth, false, 'no fan-out for a refused request');
console.log('✔ onRequestCreated refuses a third live request and a sixth in a day');

// 6. A released request starts fresh: server-timed window, no leftovers from the last donor.
await first.update({
  status: 'matched', matched_donor_id: 'd9', matched_at: Timestamp.now(), nudged_donor_at: Timestamp.now(),
  donor_confirmed_at: Timestamp.now(), chat_closed_by: 'd9', last_message: { text: 'old' },
});
const oldMessage = first.collection('messages').doc('old');
const oldCall = first.collection('calls').doc('old');
await oldMessage.set({ kind: 'text', text: 'last donor', sender_uid: 'd9', sent_at: Timestamp.now() });
const aboutChat = db.doc('reports/about-chat');
const aboutPost = db.doc('reports/about-post');
await aboutChat.set({ reporter_uid: 'limit-a', reported_uid: 'd9', request_id: first.id, reason: 'Abuse', status: 'open' });
await aboutPost.set({ reporter_uid: 'x', request_id: first.id, kind: 'request', reason: 'Spam', status: 'open' });
await db.doc('donors/d9').set({ active_request_id: first.id });
await oldCall.set({ caller_uid: 'd9', callee_uid: 'r1', status: 'ended', created_at: Timestamp.now() });
await oldCall.collection('caller_candidates').doc('c').set({ candidate: 'x' });
await sleep(1500);
await first.update({ status: 'open', matched_donor_id: null, matched_at: null, released_at: FieldValue.serverTimestamp(), released_by: 'requester', expires_at: Timestamp.fromMillis(Date.now() + 30 * 3600e3) });
const reopened = await waitFor(async () => {
  const d = (await first.get()).data();
  return 'nudged_donor_at' in d ? null : d;
}, 'reopened request reset');
assert.ok(Math.abs(reopened.expires_at.toMillis() - (Date.now() + 6 * 3600e3)) < 60e3, 'expires_at reset to 6 h from now');
for (const field of ['donor_confirmed_at', 'chat_closed_by', 'last_message']) assert.equal(field in reopened, false, field);
await waitFor(async () => ((await oldMessage.get()).exists || (await oldCall.get()).exists ? null : true), 'last match chat cleared');
assert.equal((await oldCall.collection('caller_candidates').get()).size, 0, 'call candidates cleared');
assert.deepEqual((await aboutChat.get()).get('chat').map((m) => [m.sender_uid, m.text]), [['d9', 'last donor']], 'the team can still read a reported chat');
assert.equal((await aboutPost.get()).get('chat'), undefined, 'a report about the request itself gets nobody\'s chat');
await waitFor(async () => ((await db.doc('donors/d9').get()).get('active_request_id') === null ? true : null), 'a blocked donor is free for others');
console.log('✔ onRequestUpdated resets a reopened request for the next donor and clears the last chat');

// 7. Calls: the fifth unanswered one in 10 minutes is refused, and a live one ends with the match or a block.
const talk = db.doc('requests/talk');
const ring = (id, extra = {}) => talk.collection('calls').doc(id).set({
  caller_uid: 'r7', callee_uid: 'd7', caller_name: 'R', status: 'ringing', created_at: FieldValue.serverTimestamp(), ...extra,
});
const callIs = (id, status) => waitFor(async () => ((await talk.collection('calls').doc(id).get()).get('status') === status ? true : null), `call ${id} ${status}`);
await talk.set({ requester_uid: 'r7', status: 'matched', matched_donor_id: 'd7', matched_at: Timestamp.now(), created_at: Timestamp.now() });
for (let i = 1; i <= 4; i++) await ring(`c${i}`, { status: 'missed' });
await ring('c5');
await callIs('c5', 'ended');
assert.equal((await talk.collection('calls').doc('c5').get()).get('end_reason'), 'limit');
await ring('back', { caller_uid: 'd7', callee_uid: 'r7' });
await sleep(2000);
assert.equal((await talk.collection('calls').doc('back').get()).get('status'), 'ringing', 'the other person can still call');
await talk.update({ chat_closed_by: 'r7' });
await callIs('back', 'ended');
await talk.collection('calls').doc('live').set({ caller_uid: 'd7', callee_uid: 'r7', status: 'accepted', answered_at: Timestamp.now(), created_at: Timestamp.now() });
await db.doc('donors/d7').set({ active_request_id: 'talk' });
await talk.update({ status: 'cancelled' });
await callIs('live', 'ended');
await waitFor(async () => ((await db.doc('donors/d7').get()).get('active_request_id') === null ? true : null), 'the donor is freed');
console.log('✔ too many calls are refused, and a call ends with a block or a cancelled match, which frees the donor');

// 8. Stories: the first five of a day stay, also when all arrive in the same moment.
const flood = db.batch();
const at = Timestamp.now();
for (let i = 0; i < 9; i++) flood.set(db.doc(`community_stories/flood-${i}`), { author_uid: 'loud', body: 'x', created_at: at });
flood.set(db.doc('community_stories/other'), { author_uid: 'calm', body: 'x', created_at: at });
await flood.commit();
const left = () => db.collection('community_stories').where('author_uid', '==', 'loud').get();
await waitFor(async () => ((await left()).size === 5 ? true : null), 'stories over the limit removed');
await sleep(1500);
assert.deepEqual((await left()).docs.map((d) => d.id).sort(), [0, 1, 2, 3, 4].map((i) => `flood-${i}`));
assert.ok((await db.doc('community_stories/other').get()).exists, 'nobody else is touched');
console.log('✔ onStoryCreated keeps five stories a day per person');

console.log('\nAll function smoke checks passed.');
process.exit(0);
