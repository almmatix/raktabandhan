// Security-rules tests. Run from this folder:
//   npm install
//   npm test          (starts the Firestore + Storage emulators, runs, stops)
//
// Each test signs in as a specific kind of user (verified / unverified /
// admin / stranger) and checks the rules allow exactly what the app needs.

import { after, before, beforeEach, describe, test } from 'node:test';
import { readFileSync } from 'node:fs';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  deleteDoc,
  deleteField,
  doc,
  getDoc,
  getDocs,
  serverTimestamp,
  setDoc,
  Timestamp,
  updateDoc,
  addDoc,
  collection,
  writeBatch,
} from 'firebase/firestore';
import { ref, uploadBytes } from 'firebase/storage';

let env;

const verified = (uid) => env.authenticatedContext(uid, { email: `${uid}@example.com`, email_verified: true }).firestore();
const codeLogin = (uid) => env.authenticatedContext(uid, { login: 'email_otp' }).firestore();
const unverified = (uid) => env.authenticatedContext(uid, { email: `${uid}@example.com`, email_verified: false }).firestore();
const anonymous = (uid) => env.authenticatedContext(uid, { firebase: { sign_in_provider: 'anonymous' } }).firestore();
const signedOut = () => env.unauthenticatedContext().firestore();
const requireEmailProof = () => seed((db) => setDoc(doc(db, 'config/features'), { email_verified_required: true }));
const storageAs = (uid, verifiedEmail = true) =>
  env.authenticatedContext(uid, { email: `${uid}@example.com`, email_verified: verifiedEmail }).storage();

const future = (days) => Timestamp.fromMillis(Date.now() + days * 86400000);
const past = (days) => Timestamp.fromMillis(Date.now() - days * 86400000);
const hoursAgo = (h) => Timestamp.fromMillis(Date.now() - h * 3600000);

function donorDoc(extra = {}) {
  return {
    name: 'Test Donor',
    phone: '9876543210',
    email: 'donor@example.com',
    blood_group: 'O+',
    lat: 13.08,
    lng: 80.27,
    geohash: 'tf2ez',
    is_available: true,
    is_verified: false,
    is_banned: false,
    active_request_id: null,
    created_at: serverTimestamp(),
    ...extra,
  };
}

function openRequest(extra = {}) {
  return {
    requester_uid: 'requester',
    requester_name: 'Req',
    blood_group: 'O+',
    units_needed: 1,
    urgency: 'urgent',
    location_label: 'Apollo Hospital, Greams Road',
    geohash: 'tf2ezabcd',
    lat: 13.06,
    lng: 80.25,
    status: 'open',
    created_at: serverTimestamp(),
    expires_at: future(0.25),
    purge_at: future(365),
    ...extra,
  };
}

/** Seeds documents with rules disabled. */
async function seed(fn) {
  await env.withSecurityRulesDisabled(async (ctx) => fn(ctx.firestore()));
}

function register(db, uid, name = 'donor_one', extra = {}) {
  const batch = writeBatch(db);
  batch.set(doc(db, `usernames/${name}`), { uid, created_at: serverTimestamp() });
  batch.set(doc(db, `donors/${uid}`), donorDoc({ username: name, username_changed_at: serverTimestamp(), ...extra }));
  batch.set(doc(db, `donors_public/${uid}`), { name: 'Test Donor', username: name, is_verified: false, is_available: true });
  return batch.commit();
}

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-rakta-bandhan',
    firestore: { rules: readFileSync('../firestore.rules', 'utf8') },
    storage: { rules: readFileSync('../storage.rules', 'utf8') },
  });
});

after(async () => {
  await env?.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
});

describe('sign-up and verified accounts', () => {
  // Until a real email sender exists the email check is only simulated, so
  // by default an account that never proved its address may create things.
  test('by default an account with an unproven email can create a donor profile', async () => {
    await assertSucceeds(register(unverified('u1'), 'u1'));
  });

  test('once email proof is required, an unverified account cannot create a donor profile', async () => {
    await requireEmailProof();
    await assertFails(register(unverified('u1'), 'u1'));
    await assertFails(setDoc(doc(unverified('u1'), 'donors/u1'), donorDoc()));
  });

  test('anonymous accounts never count, whether or not proof is required', async () => {
    await assertFails(register(anonymous('u1'), 'u1'));
    await requireEmailProof();
    await assertFails(register(anonymous('u1'), 'u1'));
  });

  test('when proof is required, verified and emailed-code accounts still work', async () => {
    await requireEmailProof();
    await assertSucceeds(register(verified('u1'), 'u1'));
    await assertSucceeds(register(codeLogin('u2'), 'u2', 'donor_two'));
  });

  test('a verified account can create its own donor profile', async () => {
    await assertSucceeds(register(verified('u1'), 'u1'));
  });

  test('an account signed in with an emailed code counts as verified', async () => {
    await assertSucceeds(register(codeLogin('u2'), 'u2'));
    await assertSucceeds(addDoc(collection(codeLogin('u2'), 'requests'), openRequest({ requester_uid: 'u2' })));
  });

  test('login codes are never readable or writable from the app', async () => {
    await assertFails(getDoc(doc(verified('u1'), 'login_codes/anything')));
    await assertFails(setDoc(doc(verified('u1'), 'login_codes/anything'), { code_hash: 'x' }));
  });

  test('nobody can create a profile that is already verified', async () => {
    await assertFails(setDoc(doc(verified('u1'), 'donors/u1'), donorDoc({ is_verified: true })));
  });

  test('by default an unproven-email account can raise a request', async () => {
    await assertSucceeds(addDoc(collection(unverified('requester'), 'requests'), openRequest()));
  });

  test('once email proof is required, an unverified account cannot raise a request', async () => {
    await requireEmailProof();
    await assertFails(addDoc(collection(unverified('requester'), 'requests'), openRequest()));
    await assertSucceeds(addDoc(collection(verified('requester'), 'requests'), openRequest()));
  });

  test('a verified account can raise a request', async () => {
    await assertSucceeds(addDoc(collection(verified('requester'), 'requests'), openRequest()));
  });

  test('the public listing never carries a phone number', async () => {
    await assertFails(
      setDoc(doc(verified('u1'), 'donors_public/u1'), { name: 'A', blood_group: 'O+', is_available: true, is_verified: false, phone: '9' }),
    );
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc()));
    await assertSucceeds(
      setDoc(doc(verified('u1'), 'donors_public/u1'), { name: 'A', blood_group: 'O+', is_available: true, is_verified: false, area: 'Adyar, Chennai' }),
    );
  });
});

describe('private data', () => {
  test('a donor profile is readable by its owner only', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc()));
    await assertSucceeds(getDoc(doc(verified('u1'), 'donors/u1')));
    await assertFails(getDoc(doc(verified('stranger'), 'donors/u1')));
  });

  test('an open request is public; a matched one is not', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'requests/open1'), openRequest());
      await setDoc(doc(db, 'requests/matched1'), openRequest({ status: 'matched', matched_donor_id: 'donor' }));
    });
    await assertSucceeds(getDoc(doc(verified('stranger'), 'requests/open1')));
    await assertFails(getDoc(doc(verified('stranger'), 'requests/matched1')));
    await assertSucceeds(getDoc(doc(verified('donor'), 'requests/matched1')));
  });
});

describe('username claims', () => {
  const change = (db, uid, name, old, release = true) => {
    const batch = writeBatch(db);
    batch.set(doc(db, `usernames/${name}`), { uid, created_at: serverTimestamp() });
    batch.update(doc(db, `donors/${uid}`), { username: name, username_changed_at: serverTimestamp() });
    batch.update(doc(db, `donors_public/${uid}`), { username: name });
    if (old && release) batch.delete(doc(db, `usernames/${old}`));
    return batch.commit();
  };
  async function existing(changedAt = past(31)) {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/u1'), donorDoc({ username: 'donor_old', username_changed_at: changedAt }));
      await setDoc(doc(db, 'donors_public/u1'), { username: 'donor_old', is_verified: false });
      await setDoc(doc(db, 'usernames/donor_old'), { uid: 'u1', created_at: past(40) });
    });
  }
  test('registration requires a claim and matching public mirror', async () => {
    await assertFails(setDoc(doc(verified('u1'), 'donors/u1'), donorDoc({ username: 'donor_one', username_changed_at: serverTimestamp() })));
    await assertSucceeds(register(verified('u1'), 'u1'));
    await assertSucceeds(getDoc(doc(verified('u2'), 'usernames/donor_one')));
    await assertFails(register(verified('u2'), 'u2'));
  });
  test('uppercase, invalid formats and reserved names are rejected', async () => {
    for (const name of ['ABC', 'ab', '1abc', '_abc', 'bad-name', 'a'.repeat(21), 'admin', 'support', 'raktabandhan']) {
      await assertFails(register(verified('u1'), 'u1', name));
    }
  });
  test('a claim cannot be created for someone else or without the profile write', async () => {
    await assertFails(setDoc(doc(verified('u1'), 'usernames/donor_one'), { uid: 'u2', created_at: serverTimestamp() }));
    await assertFails(setDoc(doc(verified('u1'), 'usernames/donor_one'), { uid: 'u1', created_at: serverTimestamp() }));
  });
  test('claims cannot be listed, overwritten or deleted while still in use', async () => {
    await existing();
    const db = verified('u1');
    await assertFails(getDocs(collection(db, 'usernames')));
    await assertFails(updateDoc(doc(db, 'usernames/donor_old'), { created_at: serverTimestamp() }));
    await assertFails(deleteDoc(doc(db, 'usernames/donor_old')));
  });
  test('a change releases the old name and stamps a new cooldown', async () => {
    await existing();
    await assertSucceeds(change(verified('u1'), 'u1', 'donor_new', 'donor_old'));
    const old = await getDoc(doc(verified('u1'), 'usernames/donor_old'));
    if (old.exists()) throw new Error('old claim was not released');
    await assertFails(change(verified('u1'), 'u1', 'donor_next', 'donor_new'));
  });
  test('the cooldown and old-claim release cannot be bypassed', async () => {
    await existing(past(1));
    await assertFails(change(verified('u1'), 'u1', 'donor_new', 'donor_old'));
    await existing();
    await assertFails(change(verified('u1'), 'u1', 'donor_new', 'donor_old', false));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { username_changed_at: past(90) }));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { username: 'donor_new' }));
    await assertFails(updateDoc(doc(verified('u1'), 'donors_public/u1'), { username: 'donor_new' }));
  });
  test('legacy members can choose once and banned members cannot claim', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/u1'), donorDoc());
      await setDoc(doc(db, 'donors_public/u1'), { is_verified: false });
    });
    await assertSucceeds(change(verified('u1'), 'u1', 'donor_first'));
    await seed((db) => updateDoc(doc(db, 'donors/u1'), { is_banned: true, username_changed_at: past(31) }));
    await assertFails(change(verified('u1'), 'u1', 'donor_second', 'donor_first'));
  });
  test('account deletion releases its claim atomically; admin can remove claims', async () => {
    await existing();
    const db = verified('u1');
    const batch = writeBatch(db);
    batch.delete(doc(db, 'usernames/donor_old'));
    batch.delete(doc(db, 'donors/u1'));
    batch.delete(doc(db, 'donors_public/u1'));
    await assertSucceeds(batch.commit());
    await existing();
    await seed((db) => setDoc(doc(db, 'admins/admin1'), {}));
    await assertSucceeds(deleteDoc(doc(verified('admin1'), 'usernames/donor_old')));
  });
});

describe('raising a request', () => {
  const raise = (extra) => addDoc(collection(verified('requester'), 'requests'), openRequest(extra));

  test('the exact fields the app writes are accepted, with or without a username', async () => {
    await seed((db) => setDoc(doc(db, 'donors/requester'), donorDoc({ username: 'req_one' })));
    await assertSucceeds(raise({ requester_username: 'req_one' }));
    await assertSucceeds(raise({ requester_username: null }));
    await assertSucceeds(raise({ urgency: 'normal', units_needed: 10, blood_group: 'AB-' }));
  });

  test('sending the same request again cannot start it over', async () => {
    const mine = doc(verified('requester'), 'requests/r1');
    await assertSucceeds(setDoc(mine, openRequest()));
    await assertFails(setDoc(mine, openRequest()));
  });

  test('extra or missing fields are refused', async () => {
    await assertFails(raise({ notified_count: 50 }));
    await assertFails(raise({ matched_donor_id: 'someone' }));
    const { purge_at, ...noPurge } = openRequest();
    await assertFails(addDoc(collection(verified('requester'), 'requests'), noPurge));
    const { location_label, ...noPlace } = openRequest();
    await assertFails(addDoc(collection(verified('requester'), 'requests'), noPlace));
  });

  test('values out of range are refused', async () => {
    for (const bad of [
      { blood_group: 'C+' }, { units_needed: 0 }, { units_needed: 11 }, { units_needed: 1.5 }, { units_needed: '2' },
      { urgency: 'high' }, { lat: 51.5 }, { lng: -0.12 }, { lat: '13.06' }, { location_label: 'x'.repeat(201) },
      { requester_name: 'x'.repeat(201) }, { requester_username: 42 }, { geohash: 'x'.repeat(13) },
    ]) {
      await assertFails(raise(bad), JSON.stringify(bad));
    }
  });

  test('times: created_at is the server time, a phone with the wrong date can still ask, purge_at is bounded', async () => {
    await assertFails(raise({ created_at: hoursAgo(1) }));
    await assertSucceeds(raise({ expires_at: future(9) }));
    await assertSucceeds(raise({ expires_at: past(9) }));
    await assertFails(raise({ expires_at: 'tomorrow' }));
    await assertFails(raise({ purge_at: future(10) }));
    await assertFails(raise({ purge_at: future(500) }));
    await assertFails(raise({ purge_at: '2027-01-01' }));
  });
});

describe('request expiry and release', () => {
  const expire = (uid = 'stranger') =>
    updateDoc(doc(verified(uid), 'requests/r1'), { status: 'expired', expired_at: serverTimestamp() });

  test('anyone may expire a request 6 hours after it was raised', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ created_at: hoursAgo(7), expires_at: hoursAgo(1) })));
    await assertSucceeds(expire());
  });

  test('a skewed phone clock cannot expire a request early', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ created_at: hoursAgo(1), expires_at: hoursAgo(0.5) })));
    await assertFails(expire());
  });

  test('a released request runs 6 hours from its release', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ created_at: hoursAgo(10), released_at: hoursAgo(1), expires_at: hoursAgo(0.5) })));
    await assertFails(expire());
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ created_at: hoursAgo(20), released_at: hoursAgo(7), expires_at: hoursAgo(1) })));
    await assertSucceeds(expire());
  });

  test('expiring cannot change anything else', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ created_at: hoursAgo(7), expires_at: hoursAgo(1) })));
    await assertFails(updateDoc(doc(verified('stranger'), 'requests/r1'), { status: 'expired', location_label: 'Elsewhere' }));
  });

  /** The write Backend.releaseMatch makes. */
  async function release(extra = {}) {
    const db = verified('donor');
    const batch = writeBatch(db);
    batch.update(doc(db, 'requests/r1'), {
      status: 'open', matched_donor_id: null, matched_donor_name: null, matched_donor_username: deleteField(),
      matched_at: null, released_at: serverTimestamp(), expires_at: future(0.25), ...extra,
    });
    batch.update(doc(db, 'donors/donor'), { active_request_id: null });
    return batch.commit();
  }
  const seedMatch = () => seed(async (db) => {
    await setDoc(doc(db, 'donors/donor'), donorDoc({ active_request_id: 'r1' }));
    await setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor', matched_donor_name: 'D', matched_at: hoursAgo(1) }));
  });

  test('backing out leaves nothing of the donor behind, and says who did it', async () => {
    await seedMatch();
    for (const bad of [{ matched_at: 'x' }, { matched_donor_username: 'x'.repeat(1000) }, { released_by: 'requester' }, { released_by: 'team' }]) {
      await assertFails(release(bad), JSON.stringify(bad).slice(0, 40));
    }
    await assertSucceeds(release({ released_by: 'donor' }));
  });

  test('the matched donor can back out with a server-stamped release', async () => {
    await seedMatch();
    await assertFails(release({ released_at: hoursAgo(2) }));
    await assertFails(release({ expires_at: null }));
    await assertSucceeds(release({ expires_at: future(9) }), 'whatever the phone thinks the date is');
  });

  test('someone else cannot release the donor', async () => {
    await seedMatch();
    await assertFails(updateDoc(doc(verified('stranger'), 'requests/r1'), {
      status: 'open', matched_donor_id: null, released_at: serverTimestamp(), expires_at: future(0.25),
    }));
  });
});

describe('fields the app adds for this release', () => {
  test('registration may record the accepted terms, and the donor the health declaration', async () => {
    await assertSucceeds(register(verified('u1'), 'u1', 'donor_one', { terms_version: '2026-10', terms_accepted_at: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(verified('u1'), 'donors/u1'), { health_declared_at: serverTimestamp(), request_alerts: 'urgent' }));
  });

  test('a request can be reported', async () => {
    await assertSucceeds(addDoc(collection(verified('u1'), 'reports'), {
      reporter_uid: 'u1', reason: 'Looks like spam', kind: 'request', request_id: 'r1', status: 'new', created_at: serverTimestamp(),
    }));
    await assertFails(addDoc(collection(verified('u1'), 'reports'), { reporter_uid: 'u2', reason: 'x', kind: 'request', created_at: serverTimestamp() }));
  });

  test('what people send the team is short, with known fields and the server time', async () => {
    const send = (where, data) => addDoc(collection(verified('u1'), where), { created_at: serverTimestamp(), ...data });
    const issue = { reporter_uid: 'u1', reason: 'Something else', details: 'x'.repeat(8000) };
    const partner = { requester_uid: 'u1', org_name: 'Club', contact_name: 'A', work_email: 'a@example.com', interest: 'Camp', message: '' };
    await assertSucceeds(send('issue_reports', issue));
    await assertSucceeds(send('partnership_inquiries', partner));
    await assertFails(send('issue_reports', { ...issue, details: 'x'.repeat(8001) }));
    await assertFails(send('issue_reports', { ...issue, extra: 'x' }));
    await assertFails(send('issue_reports', { ...issue, created_at: future(30) }));
    await assertFails(send('partnership_inquiries', { ...partner, requester_uid: 'u2' }));
    await assertFails(send('partnership_inquiries', { ...partner, message: 'x'.repeat(8001) }));
    await assertFails(send('reports', { reporter_uid: 'u1', reason: 'x'.repeat(201), kind: 'request' }));
  });

  test('a public listing, which strangers load, stays small', async () => {
    await assertSucceeds(register(verified('u1'), 'u1', 'donor_one'));
    const mine = doc(verified('u1'), 'donors_public/u1');
    await assertSucceeds(updateDoc(mine, { name: 'Asha', area: 'Adyar, Chennai', geohash: 'tf2ezq', lat: 13.01, lng: 80.25, updated_at: serverTimestamp() }));
    for (const bad of [{ name: 'x'.repeat(201) }, { area: 'x'.repeat(201) }, { name: 5 }, { blood_group: 'any group' },
      // One of these made Find go blank on every phone nearby.
      { lat: 'abc' }, { lng: null }, { lat: 91 }, { lng: -181 }, { is_available: 'yes' }, { updated_at: 'x' }, { updated_at: future(1) },
      { blood_group: 'O-' }, { note: 'x' }]) await assertFails(updateDoc(mine, bad), JSON.stringify(bad).slice(0, 40));
  });

  test('a listing from before these limits can still be edited', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/u1'), donorDoc());
      await setDoc(doc(db, 'donors_public/u1'), { name: 'A', old_field: 1, is_verified: false, is_available: true });
    });
    await assertSucceeds(updateDoc(doc(verified('u1'), 'donors_public/u1'), { is_available: false, updated_at: serverTimestamp() }));
  });

  test('a resting donor cannot be listed as available', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/u1'), donorDoc({ is_available: false, reactivation_scheduled_at: future(30) }));
      await setDoc(doc(db, 'donors_public/u1'), { name: 'A', is_verified: false, is_available: false });
    });
    const mine = doc(verified('u1'), 'donors_public/u1');
    await assertFails(updateDoc(mine, { is_available: true }));
    await assertSucceeds(updateDoc(mine, { name: 'Asha' }));
    await seed((db) => updateDoc(doc(db, 'donors/u1'), { reactivation_scheduled_at: past(1) }));
    await assertSucceeds(updateDoc(mine, { is_available: true }));
  });

  test('chat, call and candidate docs may carry purge_at', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor' })));
    const db = verified('donor');
    await assertSucceeds(addDoc(collection(db, 'requests/r1/messages'), {
      sender_uid: 'donor', kind: 'text', text: 'Hi', sent_at: serverTimestamp(), purge_at: future(180),
    }));
    await assertSucceeds(addDoc(collection(db, 'requests/r1/calls/c1/caller_candidates'), { candidate: 'x', purge_at: future(7) }));
  });

  test('config/app is readable before sign-in; the other switches are not', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'config/app'), { min_build: 12, store_url: 'https://play.google.com/store/apps/details?id=x' });
      await setDoc(doc(db, 'config/features'), { server_jobs: true });
    });
    await assertSucceeds(getDoc(doc(signedOut(), 'config/app')));
    await assertFails(getDoc(doc(signedOut(), 'config/features')));
    await assertFails(getDocs(collection(signedOut(), 'config')));
    await assertFails(setDoc(doc(signedOut(), 'config/app'), { min_build: 1 }));
    await assertFails(setDoc(doc(verified('u1'), 'config/app'), { min_build: 1 }));
    await assertSucceeds(getDoc(doc(verified('u1'), 'config/app')));
  });
});

describe('community story editing', () => {
  test('authors edit only content and their own photo; moderation and attribution stay protected', async () => {
    await seed((db) => setDoc(doc(db, 'community_stories/story1'), { author_uid: 'u1', author_name: 'Donor', body: 'Original', topic: 'Other', created_at: past(1) }));
    const ref = doc(verified('u1'), 'community_stories/story1');
    await assertSucceeds(updateDoc(ref, { body: 'Edited', topic: 'Other', edited_at: serverTimestamp() }));
    const host = 'https://rakta-bandhan-edge.raktabandhan.workers.dev/media/';
    await assertSucceeds(updateDoc(ref, { image_path: 'community/u1/p1.jpg', image_url: `${host}community/u1/p1.jpg`, edited_at: serverTimestamp() }));
    await assertFails(updateDoc(ref, { image_url: 'https://elsewhere.example/p.jpg', edited_at: serverTimestamp() }));
    await assertFails(updateDoc(ref, { body: 'x', author_uid: 'u2', edited_at: serverTimestamp() }));
    await assertFails(updateDoc(ref, { is_hidden: false, edited_at: serverTimestamp() }));
    await assertFails(updateDoc(ref, { image_path: 'community/u2/photo.jpg', edited_at: serverTimestamp() }));
    await assertFails(updateDoc(doc(verified('u2'), 'community_stories/story1'), { body: 'x', edited_at: serverTimestamp() }));
  });
});

describe('phone verification stays server-owned and optional', () => {
  test('clients cannot grant or clear phone verification, including at signup', async () => {
    await assertFails(register(verified('u1'), 'u1', 'donor_one', { phone_verified_for: '9876543210' }));
    await assertSucceeds(register(verified('u1'), 'u1'));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { phone_verified_for: '9876543210' }));
    await seed((db) => updateDoc(doc(db, 'donors/u1'), { phone_verified_for: '9876543210' }));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { phone_verified_for: deleteField() }));
  });
  test('the disabled gate allows requests; enabled gate requires the current number', async () => {
    await seed((db) => setDoc(doc(db, 'donors/requester'), donorDoc()));
    const db = verified('requester');
    await assertSucceeds(addDoc(collection(db, 'requests'), openRequest()));
    await seed((db) => setDoc(doc(db, 'config/features'), { phone_required: true }));
    await assertFails(addDoc(collection(db, 'requests'), openRequest()));
    await seed((db) => updateDoc(doc(db, 'donors/requester'), { phone_verified_for: '9876543210' }));
    await assertSucceeds(addDoc(collection(db, 'requests'), openRequest()));
    await assertSucceeds(updateDoc(doc(db, 'donors/requester'), { phone: '9876543211' }));
    await assertFails(addDoc(collection(db, 'requests'), openRequest()));
  });
});

describe('90-day cooldown', () => {
  test('a resting donor cannot switch themselves back to available', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc({ is_available: false, reactivation_scheduled_at: future(60) })));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { is_available: true }));
  });

  test('a resting donor cannot shorten or remove the rest period', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc({ is_available: false, reactivation_scheduled_at: future(60) })));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { reactivation_scheduled_at: future(1) }));
    await assertFails(updateDoc(doc(verified('u1'), 'donors/u1'), { reactivation_scheduled_at: deleteField() }));
  });

  test('after the rest period the donor can switch back on', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc({ is_available: false, reactivation_scheduled_at: past(1) })));
    // Clearing the date too, or the next app start would undo switching off.
    await assertSucceeds(updateDoc(doc(verified('u1'), 'donors/u1'), { is_available: true, reactivation_scheduled_at: deleteField() }));
  });

  test('a donor can still edit their name while resting', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc({ is_available: false, reactivation_scheduled_at: future(60) })));
    await assertSucceeds(updateDoc(doc(verified('u1'), 'donors/u1'), { name: 'New Name' }));
  });

  test('a donor cannot start a rest period shorter than 89 days', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc()));
    const ref = doc(verified('u1'), 'donors/u1');
    await assertFails(updateDoc(ref, { is_available: false, reactivation_scheduled_at: future(30) }));
    await assertFails(updateDoc(ref, { is_available: false, reactivation_scheduled_at: future(88.9) }));
    await assertSucceeds(updateDoc(ref, { is_available: false, reactivation_scheduled_at: future(89.1) }));
  });

  test('an old, ended rest period can be left in place by later edits', async () => {
    await seed((db) => setDoc(doc(db, 'donors/u1'), donorDoc({ is_available: false, reactivation_scheduled_at: past(1) })));
    await assertSucceeds(updateDoc(doc(verified('u1'), 'donors/u1'), { is_available: true, name: 'Back' }));
  });

  test('the donor completing a donation writes a 90-day rest period (Backend._writeDonorCompletion)', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/donor'), donorDoc({ active_request_id: 'r1' }));
      await setDoc(doc(db, 'donors_public/donor'), { name: 'D', is_verified: false, is_available: true });
      await setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor', requester_confirmed_at: past(0.01) }));
    });
    const completion = (days) => {
      const db = verified('donor');
      const batch = writeBatch(db);
      batch.update(doc(db, 'requests/r1'), { donor_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: serverTimestamp() });
      batch.update(doc(db, 'donors/donor'), {
        last_donation_date: serverTimestamp(), is_available: false, active_request_id: null, reactivation_scheduled_at: future(days),
      });
      batch.update(doc(db, 'donors_public/donor'), { is_available: false, updated_at: serverTimestamp() });
      batch.set(doc(db, 'donation_history/r1'), {
        donor_id: 'donor', request_id: 'r1', donation_date: serverTimestamp(), confirmed_by: 'self',
        hospital: 'Apollo Hospital, Greams Road', blood_group: 'O+',
      });
      return batch.commit();
    };
    await assertFails(completion(10));
    await assertSucceeds(completion(90));
  });
});

describe('two-sided donation completion', () => {
  const matched = (extra = {}) => openRequest({ status: 'matched', matched_donor_id: 'donor', matched_donor_name: 'D', ...extra });

  test('the donor confirms first — the request stays matched', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), matched()));
    await assertSucceeds(updateDoc(doc(verified('donor'), 'requests/r1'), { donor_confirmed_at: serverTimestamp() }));
  });

  test('the donor cannot close the request alone', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), matched()));
    await assertFails(
      updateDoc(doc(verified('donor'), 'requests/r1'), { donor_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: serverTimestamp() }),
    );
  });

  test('the requester confirming second closes it', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), matched({ donor_confirmed_at: past(0.01) })));
    await assertSucceeds(
      updateDoc(doc(verified('requester'), 'requests/r1'), { requester_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: serverTimestamp() }),
    );
  });

  test('the requester confirming first leaves it matched; the donor then closes it', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), matched()));
    await assertFails(
      updateDoc(doc(verified('requester'), 'requests/r1'), { requester_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: serverTimestamp() }),
    );
    await assertSucceeds(updateDoc(doc(verified('requester'), 'requests/r1'), { requester_confirmed_at: serverTimestamp() }));
    await assertSucceeds(
      updateDoc(doc(verified('donor'), 'requests/r1'), { donor_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: serverTimestamp() }),
    );
  });

  test('a stranger cannot confirm anything', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), matched()));
    await assertFails(updateDoc(doc(verified('stranger'), 'requests/r1'), { donor_confirmed_at: serverTimestamp() }));
  });

  test('a confirmation cannot be back-dated', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), matched()));
    await assertFails(updateDoc(doc(verified('donor'), 'requests/r1'), { donor_confirmed_at: past(5) }));
  });
});

describe('accepting requests', () => {
  test('request documents refuse newly copied phone numbers', async () => {
    await assertSucceeds(setDoc(doc(verified('requester'), 'requests/clean'), openRequest()));
    await assertFails(setDoc(doc(verified('requester'), 'requests/leak'), openRequest({ requester_phone: '9000000000' })));
    await assertFails(updateDoc(doc(verified('requester'), 'requests/clean'), {
      requester_phone: '9000000000', requester_deleted: true,
    }));
  });

  test('legacy phone numbers can be removed while deleting an account', async () => {
    await seed((db) => setDoc(doc(db, 'requests/legacy'), openRequest({ requester_phone: '9000000000' })));
    await assertSucceeds(updateDoc(doc(verified('requester'), 'requests/legacy'), {
      requester_phone: deleteField(), requester_name: 'Deleted user', requester_deleted: true,
    }));
    const data = (await getDoc(doc(verified('requester'), 'requests/legacy'))).data();
    if (data.requester_phone !== undefined) throw new Error('legacy phone survived deletion');
  });
  /** The write Backend.acceptRequest makes: the request goes to matched and the donor's own lock moves, in one batch. */
  async function accept(uid, requestId) {
    const db = verified(uid);
    const batch = writeBatch(db);
    batch.update(doc(db, `requests/${requestId}`), {
      status: 'matched',
      matched_donor_id: uid,
      matched_donor_name: 'D',
      requester_phone: deleteField(),
      matched_donor_phone: deleteField(),
      matched_at: serverTimestamp(),
    });
    batch.update(doc(db, `donors/${uid}`), { active_request_id: requestId });
    return batch.commit();
  }

  const seedDonor = (extra = {}) => seed((db) => setDoc(doc(db, 'donors/donor'), donorDoc(extra)));

  test('a verified donor can accept an open request', async () => {
    await seedDonor();
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest()));
    await assertSucceeds(accept('donor', 'r1'));
  });

  test('an unverified account cannot accept', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest()));
    await assertFails(updateDoc(doc(unverified('donor'), 'requests/r1'), { status: 'matched', matched_donor_id: 'donor' }));
  });

  test('a donor cannot accept on someone else\'s behalf', async () => {
    await seedDonor();
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest()));
    await assertFails(updateDoc(doc(verified('donor'), 'requests/r1'), { status: 'matched', matched_donor_id: 'someone-else' }));
  });

  test('accepting respects the optional current-number verification gate', async () => {
    await seedDonor();
    await seed(async (db) => {
      await setDoc(doc(db, 'requests/r1'), openRequest());
      await setDoc(doc(db, 'config/features'), { phone_required: true });
    });
    await assertFails(accept('donor', 'r1'));
    await seed((db) => updateDoc(doc(db, 'donors/donor'), { phone_verified_for: '9876543210' }));
    await assertSucceeds(accept('donor', 'r1'));
  });

  describe('one active match per donor', () => {
    const matchedTo = (uid, extra = {}) => openRequest({ status: 'matched', matched_donor_id: uid, ...extra });

    test('accepting without taking the donor\'s own lock is refused', async () => {
      await seedDonor();
      await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest()));
      await assertFails(
        updateDoc(doc(verified('donor'), 'requests/r1'), { status: 'matched', matched_donor_id: 'donor', matched_donor_name: 'D', matched_at: serverTimestamp() }),
      );
    });

    test('a donor on a live match cannot take a second request', async () => {
      await seedDonor({ active_request_id: 'r0' });
      await seed(async (db) => {
        await setDoc(doc(db, 'requests/r0'), matchedTo('donor'));
        await setDoc(doc(db, 'requests/r1'), openRequest());
      });
      await assertFails(accept('donor', 'r1'));
    });

    test('a lock pointing at a cancelled request is replaced', async () => {
      await seedDonor({ active_request_id: 'r0' });
      await seed(async (db) => {
        await setDoc(doc(db, 'requests/r0'), matchedTo('donor', { status: 'cancelled' }));
        await setDoc(doc(db, 'requests/r1'), openRequest());
      });
      await assertSucceeds(accept('donor', 'r1'));
    });

    test('a lock pointing at a request that no longer exists is replaced', async () => {
      await seedDonor({ active_request_id: 'ghost' });
      await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest()));
      await assertSucceeds(accept('donor', 'r1'));
    });

    test('a lock pointing at someone else\'s match is replaced', async () => {
      await seedDonor({ active_request_id: 'r0' });
      await seed(async (db) => {
        await setDoc(doc(db, 'requests/r0'), matchedTo('another-donor'));
        await setDoc(doc(db, 'requests/r1'), openRequest());
      });
      await assertSucceeds(accept('donor', 'r1'));
    });

    test('a completed donation still owed its cooldown blocks a new match', async () => {
      await seedDonor({ active_request_id: 'r0' });
      await seed(async (db) => {
        await setDoc(doc(db, 'requests/r0'), matchedTo('donor', { status: 'fulfilled' }));
        await setDoc(doc(db, 'requests/r1'), openRequest());
      });
      await assertFails(accept('donor', 'r1'));
    });

    test('a resting donor cannot accept, and can once the rest is over', async () => {
      await seedDonor({ reactivation_scheduled_at: future(30) });
      await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest()));
      await assertFails(accept('donor', 'r1'));
      await seedDonor({ reactivation_scheduled_at: past(1) });
      await assertSucceeds(accept('donor', 'r1'));
    });
  });
});

describe('donation records', () => {
  const fulfilled = (extra = {}) =>
    openRequest({
      status: 'fulfilled',
      matched_donor_id: 'donor',
      donor_confirmed_at: past(0.02),
      requester_confirmed_at: past(0.01),
      fulfilled_at: past(0.01),
      ...extra,
    });
  const record = (extra = {}) => ({
    donor_id: 'donor',
    request_id: 'r1',
    donation_date: serverTimestamp(),
    confirmed_by: 'self',
    hospital: 'Apollo Hospital, Greams Road',
    blood_group: 'O+',
    ...extra,
  });

  test('the donor who completes the request writes their record in the same transaction', async () => {
    await seed((db) =>
      setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor', requester_confirmed_at: past(0.01) })),
    );
    const db = verified('donor');
    const batch = writeBatch(db);
    batch.update(doc(db, 'requests/r1'), { donor_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: serverTimestamp() });
    batch.set(doc(db, 'donation_history/r1'), record());
    await assertSucceeds(batch.commit());
  });

  test('the donor\'s app can write the record after the requester completed the request', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), fulfilled()));
    await assertSucceeds(setDoc(doc(verified('donor'), 'donation_history/r1'), record()));
  });

  test('a record for an unfinished request is refused', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor' })));
    await assertFails(setDoc(doc(verified('donor'), 'donation_history/r1'), record()));
  });

  test('a record for a request that does not exist is refused', async () => {
    await assertFails(setDoc(doc(verified('donor'), 'donation_history/r1'), record()));
  });

  test('a record for someone else\'s donation is refused', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), fulfilled({ matched_donor_id: 'another-donor' })));
    await assertFails(setDoc(doc(verified('donor'), 'donation_history/r1'), record()));
  });

  test('the record must be keyed by the request id', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), fulfilled()));
    await assertFails(addDoc(collection(verified('donor'), 'donation_history'), record()));
    await assertFails(setDoc(doc(verified('donor'), 'donation_history/other'), record()));
  });

  test('a second record for the same request is refused', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'requests/r1'), fulfilled());
      await setDoc(doc(db, 'donation_history/r1'), { ...record(), donation_date: past(1) });
    });
    await assertFails(setDoc(doc(verified('donor'), 'donation_history/r1'), record()));
  });

  test('the record names the donor\'s own blood group, which can differ from the patient\'s', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/donor'), donorDoc({ blood_group: 'O-' }));
      await setDoc(doc(db, 'requests/r1'), fulfilled());
    });
    const d = verified('donor');
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ blood_group: 'A+' })));
    await assertSucceeds(setDoc(doc(d, 'donation_history/r1'), record({ blood_group: 'O-' })));
  });

  test('extra fields, an admin stamp, a back-dated time or the wrong details are refused', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), fulfilled()));
    const d = verified('donor');
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ verified_by: 'donor' })));
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ confirmed_by: 'admin' })));
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ donation_date: past(30) })));
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ hospital: 'Somewhere else' })));
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ blood_group: 'AB-' })));
    await assertFails(setDoc(doc(d, 'donation_history/r1'), record({ donor_id: 'someone-else' })));
  });

  test('an admin can still write any record', async () => {
    await seed((db) => setDoc(doc(db, 'admins/boss'), { role: 'admin' }));
    await assertSucceeds(
      setDoc(doc(verified('boss'), 'donation_history/anything'), { ...record({ request_id: 'whatever' }), confirmed_by: 'admin', verified_by: 'boss' }),
    );
  });
});

describe('chat', () => {
  test('only the two matched people can message, while matched', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor' })));
    await assertSucceeds(addDoc(collection(verified('donor'), 'requests/r1/messages'), msg('donor')));
    await assertSucceeds(addDoc(collection(verified('donor'), 'requests/r1/messages'), msg('donor', { kind: 'location', lat: 13.1, lng: 80.2 })));
    await assertSucceeds(addDoc(collection(verified('donor'), 'requests/r1/messages'), msg('donor', { kind: 'call', call_seconds: null })));
    await assertFails(addDoc(collection(verified('stranger'), 'requests/r1/messages'), msg('stranger')));
  });
  const msg = (uid, extra = {}) => ({ sender_uid: uid, kind: 'text', text: 'On my way', sent_at: serverTimestamp(), purge_at: future(180), ...extra });

  test('messages are short, carry the server time and an end date, and nothing else', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor' })));
    const { purge_at, ...forever } = msg('donor');
    for (const bad of [msg('donor', { text: 'x'.repeat(4001) }), msg('donor', { sent_at: future(30) }), msg('donor', { extra: 'x'.repeat(100000) }), forever]) {
      await assertFails(addDoc(collection(verified('donor'), 'requests/r1/messages'), bad));
    }
  });

  test('a place is two numbers and a call a number of seconds: anything else would break the chat for both', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor' })));
    const send = (extra) => addDoc(collection(verified('donor'), 'requests/r1/messages'), msg('donor', extra));
    for (const bad of [{ lat: 'x' }, { lng: 'x' }, { kind: 'location', lat: 130, lng: 80 }, { kind: 'location', lat: 13 }, { kind: 'call', call_seconds: 'x' }, { call_seconds: 1.5 }]) {
      await assertFails(send(bad), JSON.stringify(bad));
    }
    await assertSucceeds(send({ kind: 'call', text: 'ended', call_seconds: 42 }));
  });

  test('after a block, or once the match is over, nothing new reaches the other person\'s inbox', async () => {
    const write = (fields) => updateDoc(doc(verified('donor'), 'requests/r1'), fields);
    const preview = { last_message: { text: 'Hi', sender_uid: 'donor', sent_at: serverTimestamp() }, donor_read_at: serverTimestamp() };
    for (const state of [{ chat_closed_by: 'requester' }, { status: 'fulfilled' }, { status: 'cancelled' }]) {
      await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor', ...state })));
      await assertFails(write(preview), JSON.stringify(state));
      await assertSucceeds(write({ donor_read_at: serverTimestamp() }), 'reading what is there stays possible');
    }
  });

  test('every time on a request is the server\'s: another phone reads it as a time', async () => {
    const match = (extra) => seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor', matched_donor_name: 'D', ...extra })));
    const as = (uid, fields) => updateDoc(doc(verified(uid), 'requests/r1'), fields);
    for (const bad of ['x', 5, future(1)]) {
      await match();
      await assertFails(as('requester', { requester_read_at: bad }));
      await assertFails(as('donor', { donor_read_at: bad }));
      await assertFails(as('requester', { status: 'cancelled', cancelled_at: bad }));
      await assertFails(as('donor', { chat_closed_by: 'donor', chat_closed_at: bad }));
      await match({ requester_confirmed_at: hoursAgo(1) });
      await assertFails(as('donor', { donor_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: bad }));
      await match({ donor_confirmed_at: hoursAgo(1) });
      await assertFails(as('requester', { requester_confirmed_at: serverTimestamp(), status: 'fulfilled', fulfilled_at: bad }));
      await match({ status: 'open', matched_donor_id: null, created_at: hoursAgo(7), expires_at: hoursAgo(1) });
      await assertFails(as('stranger', { status: 'expired', expired_at: bad }));
    }
    await assertSucceeds(as('stranger', { status: 'expired', expired_at: serverTimestamp() }));
  });

  test('the inbox preview is the sender\'s own, short and stamped by the server', async () => {
    await seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({ status: 'matched', matched_donor_id: 'donor' })));
    const preview = (extra) => updateDoc(doc(verified('donor'), 'requests/r1'), {
      last_message: { text: 'Hi', sender_uid: 'donor', sent_at: serverTimestamp(), ...extra }, donor_read_at: serverTimestamp(),
    });
    await assertFails(preview({ sender_uid: 'requester' }));
    await assertFails(preview({ text: 'x'.repeat(4101) }));
    await assertFails(preview({ sent_at: future(30) }));
    await assertSucceeds(preview({}));
  });
});

describe('community posts', () => {
  beforeEach(() => seed(async (db) => {
    await setDoc(doc(db, 'donors/u1'), donorDoc({ username: 'donor_one' }));
    await setDoc(doc(db, 'donors/u2'), donorDoc({ username: 'donor_two' }));
  }));
  const photo = (path) => ({ image_path: path, image_url: `https://rakta-bandhan-edge.raktabandhan.workers.dev/media/${path}` });
  const post = (uid, extra = {}) => ({
    author_uid: uid,
    author_username: 'donor_one',
    topic: 'Gratitude',
    body: 'Thank you to everyone who came.',
    created_at: serverTimestamp(),
    ...extra,
  });

  test('a verified member can post, with a photo in their own folder', async () => {
    await assertSucceeds(addDoc(collection(verified('u1'), 'community_stories'), post('u1', photo('community/u1/p1.jpg'))));
  });

  test('every phone loads the photo, so it can only come from our photo server', async () => {
    const path = 'community/u1/p1.jpg';
    for (const bad of [
      { image_path: path, image_url: 'https://elsewhere.example/p.jpg' }, { image_url: 'https://elsewhere.example/p.jpg' }, { image_path: path },
      { image_path: path, image_url: `https://elsewhere.example/media/${path}` },
    ]) {
      await assertFails(addDoc(collection(verified('u1'), 'community_stories'), post('u1', bad)), JSON.stringify(bad));
    }
  });

  test('a post is under the author\'s own username, short, and has no extra fields', async () => {
    for (const bad of [{ author_username: 'donor_two' }, { author_username: null }, { extra: 'x'.repeat(100000) }, { topic: 'x'.repeat(81) }, { is_hidden: false }, { created_at: future(30) }, { image_aspect: 'wide' }]) {
      await assertFails(addDoc(collection(verified('u1'), 'community_stories'), post('u1', bad)), JSON.stringify(bad).slice(0, 60));
    }
  });

  test('a post never carries the author\'s real name', async () => {
    await assertFails(addDoc(collection(verified('u1'), 'community_stories'), post('u1', { author_name: 'Real Name' })));
    await assertSucceeds(addDoc(collection(verified('u1'), 'community_stories'), post('u1')));
  });

  test('a post cannot point at someone else\'s photo', async () => {
    await assertFails(addDoc(collection(verified('u1'), 'community_stories'), post('u1', photo('community/u2/p1.jpg'))));
  });

  test('only the author (or an admin) can delete a post', async () => {
    await seed((db) => setDoc(doc(db, 'community_stories/s1'), post('u1')));
    await assertFails(deleteDoc(doc(verified('u2'), 'community_stories/s1')));
    await assertSucceeds(deleteDoc(doc(verified('u1'), 'community_stories/s1')));
  });
});

describe('impact counter', () => {
  const impact = (n, month = '2026-10') => ({ month_key: month, donations_this_month: n, updated_at: serverTimestamp() });
  const serverJobsOn = () => seed((db) => setDoc(doc(db, 'config/features'), { server_jobs: true }));

  test('before functions are deployed, the app bumps it by exactly one', async () => {
    await assertSucceeds(setDoc(doc(verified('u1'), 'public_stats/impact'), impact(1)));
    await assertSucceeds(updateDoc(doc(verified('u2'), 'public_stats/impact'), impact(2)));
    await assertFails(updateDoc(doc(verified('u2'), 'public_stats/impact'), impact(9)), 'jumping by more than one');
    await assertSucceeds(updateDoc(doc(verified('u2'), 'public_stats/impact'), impact(1, '2026-11')), 'a new month starts again at 1');
  });

  test('once server jobs are on, only an admin can change it', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'public_stats/impact'), impact(5));
      await setDoc(doc(db, 'admins/boss'), { role: 'admin' });
    });
    await assertSucceeds(updateDoc(doc(verified('u1'), 'public_stats/impact'), impact(6)));
    await serverJobsOn();
    await assertFails(updateDoc(doc(verified('u1'), 'public_stats/impact'), impact(7)));
    await assertFails(setDoc(doc(verified('u1'), 'public_stats/other'), impact(1)));
    await assertSucceeds(updateDoc(doc(verified('boss'), 'public_stats/impact'), impact(40)));
  });

  test('config switches can be read by anyone signed in and written only by an admin', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'config/features'), { server_jobs: false });
      await setDoc(doc(db, 'admins/boss'), { role: 'admin' });
    });
    await assertSucceeds(getDoc(doc(verified('u1'), 'config/features')));
    await assertFails(updateDoc(doc(verified('u1'), 'config/features'), { server_jobs: true }));
    await assertSucceeds(updateDoc(doc(verified('boss'), 'config/features'), { server_jobs: true }));
  });
});

describe('admin-only areas', () => {
  test('only an admin can queue a broadcast', async () => {
    await seed((db) => setDoc(doc(db, 'admins/boss'), { role: 'admin' }));
    const b = { title: 'Blood camp Sunday', body: 'Adyar, 9am', blood_group: null, created_at: serverTimestamp() };
    await assertFails(addDoc(collection(verified('u1'), 'broadcasts'), b));
    await assertSucceeds(addDoc(collection(verified('boss'), 'broadcasts'), b));
  });

  test('a testimonial needs the member\'s consent and goes to the private queue', async () => {
    const t = { author_uid: 'u1', name: 'A', quote: 'Found a donor in twenty minutes.', role: 'Patient’s son', created_at: serverTimestamp() };
    await assertFails(addDoc(collection(verified('u1'), 'testimonial_submissions'), t));
    await assertSucceeds(addDoc(collection(verified('u1'), 'testimonial_submissions'), { ...t, consent_to_publish: true }));
    await assertFails(addDoc(collection(verified('u1'), 'testimonials'), t));
  });

  test('nobody asks, accepts or writes a testimonial under another member\'s username', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'donors/u1'), donorDoc({ username: 'asha' }));
      await setDoc(doc(db, 'donors/requester'), donorDoc({ username: 'priya' }));
    });
    const quote = (username) => addDoc(collection(verified('u1'), 'testimonial_submissions'),
      { author_uid: 'u1', name: 'A', username, quote: 'Thank you!', role: '', consent_to_publish: true, created_at: serverTimestamp() });
    await assertFails(quote('priya'));
    await assertSucceeds(quote('asha'));
    const ask = (requester_username) => addDoc(collection(verified('requester'), 'requests'), openRequest({ requester_username }));
    await assertFails(ask('asha'));
    await assertSucceeds(ask('priya'));
    await assertSucceeds(ask(null));
    // Without a profile there is no username to show.
    await assertFails(addDoc(collection(verified('nobody'), 'requests'), openRequest({ requester_uid: 'nobody', requester_username: 'asha' })));
  });

  test('a short testimonial is accepted; empty and over-long ones are refused', async () => {
    const t = { author_uid: 'u1', name: 'A', role: '', consent_to_publish: true, created_at: serverTimestamp() };
    const col = () => collection(verified('u1'), 'testimonial_submissions');
    await assertSucceeds(addDoc(col(), { ...t, quote: 'Thank you!' }));
    await assertSucceeds(addDoc(col(), { ...t, quote: 'x'.repeat(2400) }));
    await assertFails(addDoc(col(), { ...t, quote: '' }));
    await assertFails(addDoc(col(), { ...t, quote: 'x'.repeat(2401) }));
  });

  test('members cannot read the testimonial queue', async () => {
    await seed((db) => setDoc(doc(db, 'testimonial_submissions/t1'), { author_uid: 'u1', quote: 'x'.repeat(20), consent_to_publish: true }));
    await assertFails(getDoc(doc(verified('u2'), 'testimonial_submissions/t1')));
  });

  test('an admin approves a queued testimonial in one batch and can reject another', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'admins/boss'), { role: 'admin' });
      await setDoc(doc(db, 'testimonial_submissions/t1'), { author_uid: 'u1', name: 'A', quote: 'x'.repeat(20), consent_to_publish: true });
      await setDoc(doc(db, 'testimonial_submissions/t2'), { author_uid: 'u2', name: 'B', quote: 'y'.repeat(20), consent_to_publish: true });
    });
    const adminDb = verified('boss');
    const batch = writeBatch(adminDb);
    batch.set(doc(adminDb, 'testimonials/live1'), { quote: 'x'.repeat(20), name: 'A', role: '', author_uid: 'u1', submitted_by_member: true, created_at: serverTimestamp() });
    batch.delete(doc(adminDb, 'testimonial_submissions/t1'));
    await assertSucceeds(batch.commit());
    await assertSucceeds(deleteDoc(doc(adminDb, 'testimonial_submissions/t2')));
    // the same batch from a member is refused
    const memberDb = verified('u1');
    const bad = writeBatch(memberDb);
    bad.set(doc(memberDb, 'testimonials/live2'), { quote: 'z'.repeat(20), name: 'A', created_at: serverTimestamp() });
    await assertFails(bad.commit());
  });
});

describe('admin: confirm a donation, feature switches', () => {
  const seedMatched = () => seed(async (db) => {
    await setDoc(doc(db, 'admins/boss'), { role: 'admin' });
    await setDoc(doc(db, 'requests/r1'), {
      requester_uid: 'u1', blood_group: 'O+', units_needed: 1, status: 'matched', matched_donor_id: 'u2',
      location_label: 'Apollo, Greams Road', created_at: serverTimestamp(),
    });
    await setDoc(doc(db, 'donors/u2'), { name: 'D', blood_group: 'O+', is_available: false, active_request_id: 'r1' });
    await setDoc(doc(db, 'donors_public/u2'), { name: 'D', blood_group: 'O+', is_available: false });
  });

  test('an admin can close a matched request as donated, start the rest period and record it', async () => {
    await seedMatched();
    const db = verified('boss');
    const batch = writeBatch(db);
    batch.update(doc(db, 'requests/r1'), { status: 'fulfilled', fulfilled_at: serverTimestamp(), fulfilled_by: 'boss' });
    batch.update(doc(db, 'donors/u2'), {
      last_donation_date: serverTimestamp(), is_available: false, active_request_id: null, reactivation_scheduled_at: future(90),
    });
    batch.update(doc(db, 'donors_public/u2'), { is_available: false, updated_at: serverTimestamp() });
    batch.set(doc(db, 'donation_history/r1'), {
      donor_id: 'u2', request_id: 'r1', donation_date: serverTimestamp(), confirmed_by: 'admin', verified_by: 'boss',
      hospital: 'Apollo, Greams Road', blood_group: 'O+',
    });
    batch.set(doc(db, 'public_stats/impact'), { month_key: '2026-10', donations_this_month: 1, updated_at: serverTimestamp() });
    await assertSucceeds(batch.commit());
  });

  test('a member cannot write an admin-confirmed history record', async () => {
    await seedMatched();
    await assertFails(setDoc(doc(verified('u2'), 'donation_history/r1'), {
      donor_id: 'u2', request_id: 'r1', donation_date: serverTimestamp(), confirmed_by: 'admin', verified_by: 'u2',
      hospital: 'Apollo, Greams Road', blood_group: 'O+',
    }));
  });

  test('only an admin can flip a feature switch, and anyone signed in can read it', async () => {
    await seed((db) => setDoc(doc(db, 'admins/boss'), { role: 'admin' }));
    const flag = { phone_required: true, updated_by: 'boss', updated_at: serverTimestamp() };
    await assertFails(setDoc(doc(verified('u1'), 'config/features'), flag, { merge: true }));
    await assertSucceeds(setDoc(doc(verified('boss'), 'config/features'), flag, { merge: true }));
    await assertSucceeds(getDoc(doc(verified('u1'), 'config/features')));
  });
});

describe('private support conversations', () => {
  const summary = (id, uid = 'u1', extra = {}) => ({
    source_collection: 'issue_reports', source_id: id, reporter_uid: uid,
    title: 'Need help', body: 'Please help with my account', status: 'new', created_at: serverTimestamp(), ...extra,
  });
  const reply = (extra = {}) => ({
    source_collection: 'issue_reports', source_id: 's1', to_uid: 'u1',
    body: 'Here is how to proceed.', created_by: 'boss', created_at: serverTimestamp(), ...extra,
  });
  const inbox = () => seed(async (db) => {
    await setDoc(doc(db, 'admins/boss'), { role: 'admin' });
    await setDoc(doc(db, 'issue_reports/s1'), { reporter_uid: 'u1', admin_note: 'Private moderation note' });
  });

  test('submission and safe author copy commit together; internal inbox stays private', async () => {
    const db = verified('u1');
    const batch = writeBatch(db);
    batch.set(doc(db, 'issue_reports/s1'), { reporter_uid: 'u1', reason: 'Other', details: 'Help', created_at: serverTimestamp() });
    batch.set(doc(db, 'support_submissions/s1'), summary('s1'));
    await assertSucceeds(batch.commit());
    await assertSucceeds(getDoc(doc(db, 'support_submissions/s1')));
    await assertFails(getDoc(doc(db, 'issue_reports/s1')));
    await assertFails(getDoc(doc(verified('u2'), 'support_submissions/s1')));
    await assertFails(getDocs(collection(verified('u2'), 'support_submissions')));
  });

  test('members cannot forge ownership, status, notes or a nonexistent source', async () => {
    await inbox();
    await assertFails(setDoc(doc(verified('u2'), 'support_submissions/s1'), summary('s1', 'u2')));
    await assertFails(setDoc(doc(verified('u1'), 'support_submissions/missing'), summary('missing')));
    await assertFails(setDoc(doc(verified('u1'), 'support_submissions/s1'), summary('s1', 'u1', { status: 'resolved' })));
    await assertFails(setDoc(doc(verified('u1'), 'support_submissions/s1'), summary('s1', 'u1', { admin_note: 'Fake' })));
    await requireEmailProof();
    await assertFails(setDoc(doc(unverified('u1'), 'support_submissions/s1'), summary('s1')));
  });

  test('only an admin can reply to the actual author, with bounded immutable text', async () => {
    await inbox();
    await assertFails(setDoc(doc(verified('u1'), 'support_replies/r1'), reply({ created_by: 'u1' })));
    await assertFails(setDoc(doc(verified('boss'), 'support_replies/r1'), reply({ to_uid: 'u2' })));
    await assertFails(setDoc(doc(verified('boss'), 'support_replies/r1'), reply({ body: 'x'.repeat(2001) })));
    await assertFails(setDoc(doc(verified('boss'), 'support_replies/r1'), reply({ source_id: 'missing' })));
    await assertSucceeds(setDoc(doc(verified('boss'), 'support_replies/r1'), reply()));
    await assertSucceeds(getDoc(doc(verified('u1'), 'support_replies/r1')));
    await assertFails(getDoc(doc(verified('u2'), 'support_replies/r1')));
    await assertFails(updateDoc(doc(verified('u1'), 'support_replies/r1'), { body: 'Forged' }));
    await assertFails(updateDoc(doc(verified('boss'), 'support_replies/r1'), { body: 'Replacement' }));
    await assertSucceeds(deleteDoc(doc(verified('u1'), 'support_replies/r1')));
  });

  test('members cannot change triage but may remove their safe copy on deletion', async () => {
    await inbox();
    await seed((db) => setDoc(doc(db, 'support_submissions/s1'), summary('s1')));
    await assertFails(updateDoc(doc(verified('u1'), 'support_submissions/s1'), { status: 'resolved' }));
    await assertSucceeds(updateDoc(doc(verified('boss'), 'support_submissions/s1'), { status: 'resolved' }));
    await assertFails(deleteDoc(doc(verified('u2'), 'support_submissions/s1')));
    await assertSucceeds(deleteDoc(doc(verified('u1'), 'support_submissions/s1')));
  });
});

describe('storage: community photos', () => {
  const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0]);

  test('a verified member can upload an image to their own folder', async () => {
    await assertSucceeds(uploadBytes(ref(storageAs('u1'), 'community/u1/p1.jpg'), jpeg, { contentType: 'image/jpeg' }));
  });

  test('uploading into someone else\'s folder is refused', async () => {
    await assertFails(uploadBytes(ref(storageAs('u1'), 'community/u2/p1.jpg'), jpeg, { contentType: 'image/jpeg' }));
  });

  test('non-images are refused', async () => {
    await assertFails(uploadBytes(ref(storageAs('u1'), 'community/u1/x.pdf'), jpeg, { contentType: 'application/pdf' }));
  });

  test('files over 2 MB are refused', async () => {
    await assertFails(uploadBytes(ref(storageAs('u1'), 'community/u1/big.jpg'), new Uint8Array(2 * 1024 * 1024 + 1), { contentType: 'image/jpeg' }));
  });

  test('unverified accounts cannot upload', async () => {
    await assertFails(uploadBytes(ref(storageAs('u1', false), 'community/u1/p1.jpg'), jpeg, { contentType: 'image/jpeg' }));
  });
});

describe('voice calls', () => {
  const sdp = (type) => ({ type, sdp: 'v=0' });
  const newCall = (extra = {}) => ({
    caller_uid: 'donor', callee_uid: 'requester', caller_name: 'Don', status: 'ringing',
    offer: sdp('offer'), created_at: serverTimestamp(), purge_at: future(7), ...extra,
  });
  const secondsAgo = (s) => Timestamp.fromMillis(Date.now() - s * 1000);
  const seedMatch = (extra = {}) => seed((db) => setDoc(doc(db, 'requests/r1'), openRequest({
    status: 'matched', matched_donor_id: 'donor', matched_donor_name: 'Don', matched_at: hoursAgo(1), ...extra,
  })));
  const seedCall = (extra = {}) => seed((db) => setDoc(doc(db, 'requests/r1/calls/c1'), newCall({ created_at: secondsAgo(5), ...extra })));
  const place = (uid, extra) => setDoc(doc(verified(uid), 'requests/r1/calls/c1'), newCall(extra));
  const move = (uid, change) => updateDoc(doc(verified(uid), 'requests/r1/calls/c1'), change);
  const over = (status, extra = {}) => ({ status, ended_at: serverTimestamp(), ...extra });
  const accept = (extra = {}) => ({ status: 'accepted', answer: sdp('answer'), answered_at: serverTimestamp(), ...extra });

  test('either matched person can ring the other, under the name on the match', async () => {
    await seedMatch();
    await assertSucceeds(place('donor'));
    await assertSucceeds(setDoc(doc(verified('requester'), 'requests/r1/calls/c2'), newCall({ caller_uid: 'requester', callee_uid: 'donor', caller_name: 'Req' })));
  });

  // ActiveCall._place relies on this when only the server's reply got lost.
  test('the same call written twice is refused, and then the caller can read whether it is there', async () => {
    await seedMatch();
    const call = doc(verified('donor'), 'requests/r1/calls/c1');
    await assertFails(getDoc(call));
    await assertSucceeds(place('donor'));
    await assertFails(place('donor'));
    await assertSucceeds(getDoc(call));
  });

  test('a faked name, a stranger, the wrong person, a wrong start time or extra fields are refused', async () => {
    await seedMatch();
    await assertFails(place('donor', { caller_name: 'Apollo Hospital' }));
    await assertFails(place('stranger', { caller_uid: 'stranger' }));
    await assertFails(place('donor', { caller_uid: 'requester', callee_uid: 'donor', caller_name: 'Req' }));
    await assertFails(place('donor', { callee_uid: 'donor' }));
    await assertFails(place('donor', { callee_uid: 'stranger' }));
    await assertFails(place('donor', { created_at: hoursAgo(1) }));
    await assertFails(place('donor', { status: 'accepted' }));
    await assertFails(place('donor', { answered_at: serverTimestamp() }));
    await assertFails(place('donor', { offer: { type: 'offer', sdp: 'x'.repeat(20001) } }));
    await assertFails(place('donor', { purge_at: future(500) }));
  });

  test('no call without a live match, or after a block', async () => {
    for (const state of [{ status: 'open' }, { status: 'cancelled' }, { status: 'fulfilled' }, { chat_closed_by: 'requester' }]) {
      await seedMatch(state);
      await assertFails(place('donor'), JSON.stringify(state));
    }
  });

  test('the person called answers, declines or is busy; the caller can only give up', async () => {
    await seedMatch();
    await seedCall();
    await assertFails(move('donor', accept()));
    await assertFails(move('donor', over('declined')));
    await assertFails(move('donor', over('busy')));
    await assertFails(move('stranger', over('ended')));
    await assertFails(move('requester', accept({ answer: { type: 'answer', sdp: 5 } })));
    await assertFails(move('requester', accept({ caller_name: 'x' })));
    await assertSucceeds(move('requester', accept()));
    for (const status of ['declined', 'busy']) {
      await seedCall();
      await assertSucceeds(move('requester', over(status)), status);
    }
    await seedCall();
    await assertSucceeds(move('donor', over('missed')));
  });

  test('the first of two answers counts: nothing moves a call that is over, or answers it twice', async () => {
    await seedMatch();
    for (const status of ['declined', 'busy', 'missed', 'ended']) {
      await seedCall({ status });
      await assertFails(move('requester', accept()), status);
      await assertFails(move('donor', over('missed')), status);
      await assertFails(move('donor', over('ended')), status);
    }
    await seedCall({ status: 'accepted', answered_at: secondsAgo(1) });
    await assertFails(move('requester', accept()));
    await assertFails(move('donor', over('missed')));
    await assertFails(move('requester', over('declined')));
    await assertSucceeds(move('donor', over('ended')));
  });

  test('a call left ringing can be cleared by the person called after 40 seconds, not before', async () => {
    await seedMatch();
    await seedCall({ created_at: secondsAgo(20) });
    await assertFails(move('requester', over('missed')));
    await seedCall({ created_at: secondsAgo(50) });
    await assertSucceeds(move('requester', over('missed')));
  });

  test('a dropped call is repaired: the caller offers again, the other answers again', async () => {
    await seedMatch();
    await seedCall({ status: 'accepted', answer: sdp('answer'), answered_at: secondsAgo(1) });
    await assertSucceeds(move('donor', { offer: { type: 'offer', sdp: 'v=1' } }));
    await assertSucceeds(move('requester', { answer: { type: 'answer', sdp: 'v=1' } }));
    await assertFails(move('donor', { answer: { type: 'answer', sdp: 'v=2' } }));
    await assertFails(move('requester', { offer: { type: 'offer', sdp: 'v=2' } }));
  });

  test('a normal phone call puts the call on hold: each may say so for themselves, and only while talking', async () => {
    await seedMatch();
    await seedCall();
    await assertFails(move('donor', { held_by: 'donor' }));
    await seedCall({ status: 'accepted', answer: sdp('answer'), answered_at: secondsAgo(1) });
    for (const uid of ['donor', 'requester']) {
      await assertSucceeds(move(uid, { held_by: uid }));
      await assertSucceeds(move(uid, { held_by: null }));
    }
    await assertFails(move('donor', { held_by: 'requester' }));
    await assertFails(move('stranger', { held_by: 'stranger' }));
  });

  test('candidates are small and belong to the two people', async () => {
    await seedMatch();
    await seedCall();
    const add = (uid, extra) => addDoc(collection(verified(uid), 'requests/r1/calls/c1/caller_candidates'), { candidate: 'x', sdpMid: '0', sdpMLineIndex: 0, purge_at: future(7), ...extra });
    await assertSucceeds(add('donor'));
    await assertFails(add('stranger'));
    await assertFails(add('donor', { candidate: 'x'.repeat(2001) }));
    await assertFails(add('donor', { note: 'x' }));
  });
});

describe('accepting, cancelling and backing out', () => {
  const app = readFileSync('../../lib/services/backend.dart', 'utf8');
  const table = Object.fromEntries([...app.matchAll(/^  '([ABO]+[+-])': \[(.*)\],$/gm)].map((m) => [m[1], m[2].match(/[ABO]+[+-]/g)]));
  const seedDonor = (extra = {}) => seed((db) => setDoc(doc(db, 'donors/donor'), donorDoc({ username: 'don_1', ...extra })));
  const seedRequest = (extra = {}, id = 'r1') => seed((db) => setDoc(doc(db, `requests/${id}`), openRequest(extra)));

  /** The write Backend.acceptRequest makes. */
  function accept(extra = {}, { uid = 'donor', id = 'r1' } = {}) {
    const db = verified(uid);
    const batch = writeBatch(db);
    const gone = Object.fromEntries(['requester_phone', 'matched_donor_phone', 'donor_confirmed_at', 'requester_confirmed_at',
      'chat_closed_by', 'chat_closed_at', 'last_message', 'nudged_donor_at', 'nudged_requester_at'].map((k) => [k, deleteField()]));
    batch.update(doc(db, `requests/${id}`), {
      status: 'matched', matched_donor_id: uid, matched_donor_name: 'Don', matched_donor_username: 'don_1', matched_at: serverTimestamp(), ...gone, ...extra,
    });
    batch.update(doc(db, `donors/${uid}`), { active_request_id: id });
    return batch.commit();
  }
  const confirmed = { status: 'matched', matched_donor_id: 'donor', matched_donor_name: 'Don', matched_at: hoursAgo(1) };

  test('every blood group pair follows the app\'s own table', async () => {
    const groups = Object.keys(table);
    if (groups.length !== 8) throw new Error('could not read bloodCompatibility from the app');
    for (const needed of groups) {
      for (const has of groups) {
        await seedDonor({ blood_group: has });
        await seedRequest({ blood_group: needed });
        await (table[needed].includes(has) ? assertSucceeds : assertFails)(accept(), `${has} → ${needed}`);
      }
    }
  });

  test('nobody accepts their own request', async () => {
    await seedDonor();
    await seedRequest({ requester_uid: 'donor' });
    await assertFails(accept());
  });

  test('nobody brings a confirmation along to complete the donation alone', async () => {
    await seedDonor();
    await seedRequest();
    await assertFails(accept({ requester_confirmed_at: serverTimestamp() }));
    await assertFails(accept({ donor_confirmed_at: serverTimestamp() }));
    await assertFails(accept({ last_message: { text: 'x', sender_uid: 'requester' } }));
    await assertFails(accept({ units_needed: 2 }));
    await assertFails(accept({ location_label: 'Elsewhere' }));
    await assertFails(accept({ matched_donor_username: 'priya' }), 'somebody else\'s username');
    await assertSucceeds(accept());
  });

  test('what the last match left behind is cleared by the next accept', async () => {
    await seedDonor();
    await seedRequest({ released_at: hoursAgo(0.1), donor_confirmed_at: hoursAgo(1), chat_closed_by: 'someone', last_message: { text: 'old', sender_uid: 'someone' } });
    await assertSucceeds(accept());
    const after = (await getDoc(doc(verified('donor'), 'requests/r1'))).data();
    for (const k of ['donor_confirmed_at', 'chat_closed_by', 'last_message']) if (k in after) throw new Error(`${k} survived`);
  });

  test('the heaviest accept still fits the 1,000-check limit: every switch on, an old lock and leftovers', async () => {
    await seed(async (db) => {
      await setDoc(doc(db, 'config/features'), { email_verified_required: true, phone_required: true, server_jobs: true });
      await setDoc(doc(db, 'requests/old'), openRequest({ ...confirmed, status: 'cancelled' }));
    });
    await seedDonor({ active_request_id: 'old', phone_verified_for: '9876543210', username: 'don_1', username_changed_at: past(40), reactivation_scheduled_at: past(1), blood_group: 'O-' });
    await seedRequest({ blood_group: 'AB+', released_at: hoursAgo(0.1), donor_confirmed_at: hoursAgo(1), last_message: { text: 'old', sender_uid: 'someone' } });
    await assertSucceeds(accept());
  });

  /** The write ChatService.block makes when the requester blocks the donor before anyone confirmed. */
  function block({ uid = 'requester', other = 'donor', listed = true, ...extra } = {}) {
    const db = verified(uid);
    const batch = writeBatch(db);
    if (listed) batch.set(doc(db, `donors/${uid}/blocked/${other}`), { created_at: serverTimestamp() });
    batch.update(doc(db, 'requests/r1'), {
      status: 'open', matched_donor_id: null, matched_donor_name: null, matched_donor_username: deleteField(),
      requester_phone: deleteField(), matched_donor_phone: deleteField(), matched_at: null,
      released_at: serverTimestamp(), released_by: uid, expires_at: future(0.25), ...extra,
    });
    return batch.commit();
  }

  test('a requester who blocks the donor gets the request back, and that donor can\'t take it again', async () => {
    await seedDonor({ active_request_id: 'r1' });
    await seed((db) => setDoc(doc(db, 'donors/donor2'), donorDoc({ username: 'don_1' })));
    await seedRequest(confirmed);
    await assertFails(block({ listed: false }), 'only together with the block');
    await assertFails(block({ other: 'donor2' }), 'somebody else was blocked');
    await assertFails(block({ matched_donor_id: 'donor2' }), 'the requester chooses nobody');
    await assertFails(block({ uid: 'stranger' }));
    await assertSucceeds(block());
    await assertFails(accept(), 'blocked');
    await seedRequest({}, 'r2');
    await assertFails(accept({}, { id: 'r2' }), 'nor another request of the same person');
    await assertSucceeds(accept({}, { uid: 'donor2' }), 'everybody else can');
  });

  test('once the donation is confirmed a block keeps the match', async () => {
    await seedDonor({ active_request_id: 'r1' });
    await seedRequest({ ...confirmed, donor_confirmed_at: hoursAgo(0.1) });
    await assertFails(block());
    await assertSucceeds(updateDoc(doc(verified('requester'), 'requests/r1'), { chat_closed_by: 'requester', chat_closed_at: serverTimestamp() }));
  });

  test('whom somebody blocked is theirs alone to see and change', async () => {
    const entry = (uid, id) => doc(verified(uid), `donors/requester/blocked/${id}`);
    await assertSucceeds(setDoc(entry('requester', 'donor'), { created_at: serverTimestamp() }));
    await assertSucceeds(setDoc(entry('requester', 'donor'), { created_at: serverTimestamp() }), 'blocking twice');
    await assertFails(setDoc(entry('requester', 'donor2'), { created_at: serverTimestamp(), note: 'x' }));
    await assertFails(setDoc(entry('requester', 'donor2'), { created_at: 'x' }));
    await assertFails(getDoc(entry('donor', 'donor')));
    await assertFails(deleteDoc(entry('donor', 'donor')));
    await assertSucceeds(getDoc(entry('requester', 'donor')));
  });

  test('two donors, one request: only the first accept counts', async () => {
    await seedDonor();
    await seed((db) => setDoc(doc(db, 'donors/donor2'), donorDoc()));
    await seedRequest();
    await assertSucceeds(accept());
    await assertFails(accept({}, { uid: 'donor2' }));
  });

  test('the one-match lock cannot be edited away', async () => {
    await seedDonor();
    await seedRequest();
    await seedRequest({}, 'r2');
    await assertSucceeds(accept());
    const me = doc(verified('donor'), 'donors/donor');
    await assertFails(updateDoc(me, { active_request_id: null }));
    await assertFails(updateDoc(me, { active_request_id: 'nothing' }));
    await assertFails(accept({}, { id: 'r2' }));
    await seedRequest({ ...confirmed, status: 'cancelled' });
    await assertSucceeds(accept({}, { id: 'r2' }), 'a cancelled request holds nobody');
  });

  test('a completed donation frees the donor only together with the rest period', async () => {
    await seedDonor({ active_request_id: 'r1' });
    await seedRequest({ ...confirmed, status: 'fulfilled' });
    const me = doc(verified('donor'), 'donors/donor');
    await assertFails(updateDoc(me, { active_request_id: null }));
    await assertSucceeds(updateDoc(me, { active_request_id: null, is_available: false, reactivation_scheduled_at: future(90), last_donation_date: serverTimestamp() }));
  });

  test('after one side confirmed, the match can be completed but not cancelled or given back', async () => {
    const cancel = () => updateDoc(doc(verified('requester'), 'requests/r1'), { status: 'cancelled', cancelled_at: serverTimestamp() });
    const giveBack = () => {
      const db = verified('donor');
      const batch = writeBatch(db);
      batch.update(doc(db, 'requests/r1'), { status: 'open', matched_donor_id: null, matched_donor_name: null, matched_at: null, released_at: serverTimestamp(), expires_at: future(0.25) });
      batch.update(doc(db, 'donors/donor'), { active_request_id: null });
      return batch.commit();
    };
    await seedDonor({ active_request_id: 'r1' });
    for (const side of ['donor_confirmed_at', 'requester_confirmed_at']) {
      await seedRequest({ ...confirmed, [side]: hoursAgo(0.1) });
      await assertFails(cancel(), side);
      await assertFails(giveBack(), side);
    }
    await seedRequest(confirmed);
    await assertSucceeds(giveBack());
    await seedRequest(confirmed);
    await assertSucceeds(cancel());
  });

  test('cancelling changes nothing else, and names on a request can only be scrubbed', async () => {
    await seedRequest(confirmed);
    const mine = doc(verified('requester'), 'requests/r1');
    await assertFails(updateDoc(mine, { status: 'cancelled', cancelled_at: serverTimestamp(), matched_donor_id: null }));
    await assertFails(updateDoc(mine, { requester_name: 'Apollo Hospital' }));
    await assertFails(updateDoc(doc(verified('donor'), 'requests/r1'), { matched_donor_name: 'Dr Rao' }));
    const leave = (extra) => updateDoc(mine, { requester_name: 'Deleted user', requester_username: deleteField(), requester_deleted: true, last_message: deleteField(), ...extra });
    await assertFails(leave({ last_message: { text: 'x', sender_uid: 'donor' } }), 'words in the other person\'s name');
    await assertFails(leave({ requester_username: 'priya' }));
    await assertSucceeds(leave());
  });
});
