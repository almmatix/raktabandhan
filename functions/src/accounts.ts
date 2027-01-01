// What happens to the sign-in account when an admin bans, unbans or removes a
// donor. The consoles only write Firestore (is_banned, or deleting the donor
// doc); these functions carry that through to Firebase Auth, which the app
// can't touch for someone else, and take a banned or removed member out of live
// requests. Both are idempotent.

import { onDocumentDeleted, onDocumentUpdated } from 'firebase-functions/v2/firestore';
import * as logger from 'firebase-functions/logger';
import { DocumentData, FieldValue } from 'firebase-admin/firestore';

import { auth, db } from './app';
import { freeMatch } from './jobs';
import { banTransition, listedAvailable } from './lifecycle';

const userGone = (e: unknown) => (e as { code?: string }).code === 'auth/user-not-found';

/** Find reads the public listing: it says "available" only while the donor is free. Reads the newest state, so events may come late or twice. */
async function updateListing(uid: string): Promise<void> {
  const ref = db.doc(`donors_public/${uid}`);
  await db.runTransaction(async (tx) => {
    const [me, listing] = await tx.getAll(db.doc(`donors/${uid}`), ref);
    if (!me.exists || !listing.exists) return;
    const free = listedAvailable(me.data());
    if (listing.get('is_available') !== free) tx.update(ref, { is_available: free, updated_at: FieldValue.serverTimestamp() });
  });
}

/**
 * Ban: the account is disabled (it can't sign in again) and every device is
 * has its refresh sessions revoked. Unban: it can sign in again. The rules already stop a
 * banned donor writing; this closes the sign-in door too.
 */
export const onDonorUpdated = onDocumentUpdated('donors/{uid}', async (event) => {
  const { uid } = event.params;
  const before = event.data?.before.data(), after = event.data?.after.data();
  const jobs: Promise<unknown>[] = [];
  // The app writes both marks when they use the switch, also while they are helping somebody.
  if (!before?.active_request_id !== !after?.active_request_id || before?.is_available !== after?.is_available) jobs.push(updateListing(uid));
  const change = banTransition(before, after);
  const signIn = async () => {
    try {
      await auth.updateUser(uid, { disabled: change === 'ban' });
      if (change === 'ban') await auth.revokeRefreshTokens(uid);
      logger.info(change === 'ban' ? 'account disabled' : 'account re-enabled', { uid });
    } catch (e) {
      if (!userGone(e)) throw e;
    }
  };
  if (change) jobs.push(signIn());
  if (change === 'ban') jobs.push(withdrawMember(uid, 'banned', after?.active_request_id));
  // Independent: a failure in one must not skip the others.
  await Promise.all(jobs);
});

/**
 * A banned or removed member stops taking part: their own open or matched
 * requests are cancelled (freeing any donor on them), they leave the public
 * map, and the request they had [accepted] goes back to other donors. Safe to
 * run twice. A removed member's match that someone confirmed stays:
 * the donation happened, and settleQuietMatches completes it.
 */
async function withdrawMember(uid: string, why: 'banned' | 'requester_gone', accepted: unknown): Promise<void> {
  const nowMs = Date.now();
  const stays = (req: DocumentData) => why === 'requester_gone' && (req.donor_confirmed_at || req.requester_confirmed_at);
  const own = await db.collection('requests').where('requester_uid', '==', uid).where('status', 'in', ['open', 'matched']).get();
  for (const doc of own.docs) {
    await db.runTransaction(async (tx) => {
      const req = (await tx.get(doc.ref)).data();
      if ((req?.status !== 'open' && req?.status !== 'matched') || stays(req)) return;
      await freeMatch(tx, doc.ref, req.status === 'matched' ? req.matched_donor_id : undefined, nowMs, why);
    });
  }
  await db.doc(`donors_public/${uid}`).update({ is_available: false, updated_at: FieldValue.serverTimestamp() })
    .catch((e) => { if ((e as { code?: number }).code !== 5) throw e; }); // 5 = NOT_FOUND: no public listing to hide.
  if (typeof accepted !== 'string' || !accepted) return;
  const ref = db.doc(`requests/${accepted}`);
  await db.runTransaction(async (tx) => {
    const req = (await tx.get(ref)).data();
    if (req?.status === 'matched' && req.matched_donor_id === uid && !stays(req)) await freeMatch(tx, ref, uid, nowMs, undefined, 'team');
  });
}

/**
 * Removing a donor (an admin deleting them, or the last step of in-app
 * deletion) leaves nothing behind: Firestore doesn't delete a document's
 * subcollections with it, so they go here, and so does the sign-in account.
 */
export const onDonorDeleted = onDocumentDeleted('donors/{uid}', async (event) => {
  const { uid } = event.params;
  const username = event.data?.get('username');
  if (typeof username === 'string') {
    const claim = db.doc(`usernames/${username}`);
    await db.runTransaction(async (tx) => {
      // A released name may already belong to someone else by the time this
      // event is delivered. Never remove the new owner's claim.
      if ((await tx.get(claim)).get('uid') === uid) tx.delete(claim);
    });
  }
  // The app ends their matches itself before it removes the profile (AccountService); an administrator's removal doesn't.
  await withdrawMember(uid, 'requester_gone', event.data?.get('active_request_id'));
  await db.recursiveDelete(db.doc(`donors/${uid}`));
  await db.doc(`donors_public/${uid}`).delete();
  for (const [collection, field] of [
    ['support_submissions', 'reporter_uid'], ['support_replies', 'to_uid'], ['phone_index', 'uid'],
    // The app and the console delete a post's photo first (Backend.deletePhotosAndPosts).
    ['community_stories', 'author_uid'], ['testimonial_submissions', 'author_uid'], ['testimonials', 'author_uid'],
  ]) {
    for (;;) {
      const page = await db.collection(collection).where(field, '==', uid).limit(200).get();
      if (page.empty) break;
      const batch = db.batch();
      for (const doc of page.docs) batch.delete(doc.ref);
      await batch.commit();
    }
  }
  try {
    await auth.deleteUser(uid);
  } catch (e) {
    if (!userGone(e)) throw e;
  }
  logger.info('donor removed', { uid });
});
