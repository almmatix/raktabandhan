# Rakta Bandhan — edge-case QA checklist

Final regression checklist for real-device and Firebase testing. Based on the current implementation (see `CLAUDE.md`), not on planned features.

**Run from 28 December 2026 to 1 January 2027**, against local Firebase emulators with test people only: by six testers, each using the app in a different way, on a simulated Android 14 phone with a second and a third person in a browser; and by the automatic checks in `tool/` on GitHub's simulated phones, calls on Android 10 to 16, the rest on 10, 14 and 16. *Notes* names the check that covers a case. No real phone and no live service (email, push from our server, photos, call relay) was used. *Blocked* means it needs a real phone or the live services. A case not run yet says *Not tested*. Only mark *Passed* after running the case on a device or against the emulators/live project, and record what you saw under *Actual*.

How to read a case:

- [ ] **Case** — *Expected:* what the app should do. *Actual:* *(fill in)* · *Status:* Not tested · *Notes:*

Status values: Not tested / Passed / Failed / Blocked.

Test accounts needed: a requester, a donor (different blood group compatible with the requester), a third unrelated user, an admin. Test on at least one small (≈ 320–360 dp) and one normal Android phone.

Tags: **[Functions]** = needs the deployed Cloud Functions. Sign-in is always an emailed 6-digit code; on the local emulators the code is readable in `login_codes/{key}.dev_code`.

---

## 1. Authentication

- [ ] **Empty or malformed email** — *Expected:* the button stays off or a clear message shows; no code is sent. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Wrong code** — *Expected:* "That code isn’t right" with the tries left; the boxes clear; after 5 wrong tries a new code is needed. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Expired code, or an older code after "Resend"** — *Expected:* refused with "Ask for a new one". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Resend at once, or many times** — *Expected:* 30 seconds between codes, 8 a day per address, with the wait shown. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Pasting the code** — *Expected:* fills all six boxes and signs in. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Network off during sign-in** — *Expected:* "No internet connection"; the button works again; no stuck spinner. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **App killed on the code page** — *Expected:* on relaunch the sign-in page; the emailed code still works after asking again. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Double-tap "Send me a code"** — *Expected:* one email. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Log out** — *Expected:* asks first; returns to the sign-in page; Back does not return into the app. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Log out with no internet** — *Expected:* done within seconds; the next person on this phone never gets the first person’s alerts. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Signed in, no profile yet** — *Expected:* the consent page, then registration; never the main app. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Signed in, offline at launch** — *Expected:* opens the app from what the phone has saved; never strands on the splash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Suspended account, before or while the app is open** — *Expected:* the sign-in page with "This account has been suspended"; a call in progress ends. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Account deleted from another phone** — *Expected:* the app leaves for the start page and says why. *Actual:* · *Status:* Not tested · *Notes:*

## 2. Registration / verification

- [ ] **Consent page** — *Expected:* nothing about the person is saved before "I agree"; leaving the page leaves no trace. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Phone number at registration** — *Expected:* collected and kept private; no code screen; nowhere in the app is it called verified (real checking arrives in v1.1). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Required fields missing (name, blood group, area)** — *Expected:* cannot finish; the missing field is shown. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Location permission denied during registration** — *Expected:* the person can search or pin an area; no coordinates are made up. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Impossible phone number** — *Expected:* rejected with a clear message, also in "Edit details". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **ID proof upload fails / too large** — *Expected:* error shown; the profile itself is saved; no partial `donors_public` without `donors`. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Username: too short / invalid characters / taken** — *Expected:* 3–20 lowercase letters/digits/underscore, starts with a letter; taken names refused. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Username change inside 30 days** — *Expected:* refused with the date it unlocks. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **App killed mid-registration** — *Expected:* relaunch resumes at registration (no profile) without duplicate docs. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Registration double-submit** — *Expected:* one profile; `donors` and `donors_public` agree. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **"Turn on alerts" page, everything refused** — *Expected:* "Not now" always works; nothing later depends on it; the chat says what to switch on before a call. *Actual:* · *Status:* Not tested · *Notes:*

## 3. Profile / privacy

- [ ] **Settings → What others can see / cannot see** — *Expected:* two sections; phone, exact location, profile photo, ID proof only under *cannot see*. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Another user's view of my donor listing** — *Expected:* name, username, blood group, availability, ~1 km area; no phone, no exact coordinates. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Request contact info** — *Expected:* requester/donor names visible after match; no phone numbers anywhere in the UI. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Coordinates anywhere in UI** — *Expected:* never shown (`shortPlace`, area names only). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Edit personal information** — *Expected:* changes save to both `donors` and `donors_public` in one go. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Availability toggle** — *Expected:* works; blocked during the 90-day rest period with an explanation. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Download my data** — *Expected:* JSON shown, Copy all works, error message on failure. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Emergency contact** — *Expected:* kept on this phone only, number masked; Call opens the phone’s dialler with it; gone after logging out. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Delete account** — *Expected:* confirm sheet; then the profile, posts, photos and sign-in are gone and the sign-in page shows; the same email starts as a new account. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Delete account while holding an open request / accepted request** — *Expected:* open requests cancelled; accepted request returns to other donors. *Actual:* · *Status:* Not tested · *Notes:*

## 4. Blood requests

- [ ] **No requests at all (Request tab)** — *Expected:* compact empty state, "Need blood yourself?" still available. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Create request, all required fields** — *Expected:* request appears as `open` for the requester. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Create request, missing required field** — *Expected:* cannot submit; field highlighted. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Create request with location permission denied** — *Expected:* search or pin-picker works; no demo-city location stored. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Double-tap submit** — *Expected:* one request created. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Network failure on submit** — *Expected:* "No connection. …"; the request never goes out later by itself; trying again sends exactly one. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **One open request** — *Expected:* shows in "Yours"; Messages empty state says "Your request is active". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Multiple open requests** — *Expected:* all listed; Messages says "Your requests are active" → View my requests. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Cancel request** — *Expected:* goes through the confirm sheet; status `cancelled`; matched donor informed **[Functions]**. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Request already fulfilled** — *Expected:* shown as completed; no "Track request" action. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Request expired (15-min sweep or lazy expiry)** — *Expected:* status `expired`; "Expired — no donor in time". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Open the tracking screen for a deleted/missing request** — *Expected:* safe error/empty state, no crash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Malformed request document (missing blood_group / location_label / timestamps)** — *Expected:* card still renders with fallbacks; no red error screen. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Missing optional field (units, urgency, hospital note)** — *Expected:* hidden or defaulted, not "null". *Actual:* · *Status:* Not tested · *Notes:*

## 5. Find / matching

- [ ] **No matching donors nearby** — *Expected:* clear "no donors" state with next step; not an endless spinner. *Actual:* Find says so clearly. After sending a request, the searching page counts the requester himself: "1 compatible donor available". · *Status:* Failed · *Notes:* Fixed on 31 Dec: the person asking is no longer counted (match_ends_test). To be seen once more on a phone.
- [x] **Matching donor found** — *Expected:* ID-checked donors first, then nearest, as the page says; blood-group compatibility respects the recipient → donor table. *Actual:* Right groups; ID-checked first, then nearest, as the page says; O+ sees A+ requests but not O- or B-. · *Status:* Passed · *Notes:* The group chips in Find show that exact group only, not every compatible group.
- [x] **Multiple matching donors** — *Expected:* all shown (≤30 per cell); no duplicates across neighbouring cells. *Actual:* Eight donors in four neighbouring cells: each listed once, in the promised order. · *Status:* Passed · *Notes:* The limit of 30 per cell was not tried.
- [x] **Donor unavailable / on cooldown** — *Expected:* not listed or labelled; cannot accept. *Actual:* Switched-off and resting donors not listed in Find; accepting during the rest was refused. · *Status:* Passed · *Notes:* Fixed on 31 Dec: the request says "You donated recently" before the health boxes. Check resting_donor_is_told_first.
- [x] **Stale request (already matched by someone else)** — *Expected:* accept fails gracefully ("someone else accepted"); no double match. *Actual:* "No longer open. Another donor accepted it first, or it was cancelled." Match stayed with the first donor. · *Status:* Passed · *Notes:*
- [x] **Two donors accept at the same moment** — *Expected:* exactly one wins (transaction); the other sees a clear message. *Actual:* Over ten races, by script and by finger: always one winner, the other told "No longer open". · *Status:* Passed · *Notes:*
- [x] **Donor already holding another active request** — *Expected:* accept refused (`active_request_id` lock). *Actual:* Button grey: "You already have an active match"; pressing past it refused, second request stayed open. · *Status:* Passed · *Notes:* The list now says "near you" instead of "you can help with" (31 Dec).
- [ ] **Donor who is helping somebody, as others see them** — *Expected:* not in Find while the match is on; back when it falls through or after 24 quiet hours; 90 days of rest after a donation; their own page says so. *Actual:* · *Status:* Not tested · *Notes:*
- [x] **Donor backs out (release match)** — *Expected:* request reopens; requester told **[Functions]**. *Actual:* Reopens at once; the request page says "Your donor can’t make it. Your request is open to nearby donors again." · *Status:* Passed · *Notes:* Not said on any page before 31 Dec; fixed, seen on Android 10, 14 and 16 (check donor_backs_out_on_screen). The push itself needs the live server.
- [x] **Map without Google Maps key** — *Expected:* OSM tiles fallback works. *Actual:* This build has no key: OpenStreetMap tiles, pins and names all showed. · *Status:* Passed · *Notes:*
- [x] **Own request appears in own "can help" list** — *Expected:* never (requester excluded). *Actual:* Own open request only under "Yours"; "Near you" stayed empty; accepting it refused. · *Status:* Passed · *Notes:*

## 6. Donor confirmation

- [x] **Donor confirms once** — *Expected:* `donor_confirmed_at` set and the requester asked to confirm; the 90-day rest and `donation_history` (hospital + group) come only when both have confirmed. *Actual:* "Saved. Waiting for Priya to confirm they received it." Rest and record came only after Priya confirmed. · *Status:* Passed · *Notes:*
- [x] **Donor confirms twice (double-tap / retry)** — *Expected:* second call is a no-op; one history entry; one cooldown. *Actual:* Three quick taps, and two calls at once: one confirmation, one record, one rest period. · *Status:* Passed · *Notes:*
- [x] **Donor confirms while offline** — *Expected:* "No connection. …"; nothing is saved later behind their back. *Actual:* "No connection. …" after 2.5 s; nothing saved, also not 12 s after the internet came back. · *Status:* Passed · *Notes:*
- [x] **Donor confirms on a request that is no longer matched to them** — *Expected:* refused. *Actual:* Cancelled: "This request is no longer active." Given to another donor: "This match has ended." Nothing saved. · *Status:* Passed · *Notes:* "Please try again" is gone there since 31 Dec.
- [x] **Donor confirms first** — *Expected:* request stays `matched`; requester prompted to confirm. *Actual:* Request stayed matched; Priya saw "Arun Kumar says they donated, please confirm" and a red "Confirm donation received". · *Status:* Passed · *Notes:*

## 7. Requester confirmation

- [ ] **Requester confirms after donor** — *Expected:* request becomes `fulfilled`; donor sees completion. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Requester confirms first** — *Expected:* stays `matched` until the donor confirms; requester sees "Waiting for the donor to confirm". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Both confirm** — *Expected:* exactly one `fulfilled` transition; impact counter bumped once. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Requester confirms twice** — *Expected:* no duplicate effects. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Inconsistent/stale state (confirmed flags set, status not fulfilled)** — *Expected:* UI does not show contradictory prompts; no crash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Chat closes after fulfilment** — *Expected:* conversation moves to "Earlier"; no sending. *Actual:* · *Status:* Not tested · *Notes:*

## 8. Notifications / FCM

- [ ] **In-app feed empty** — *Expected:* short empty state, no fake items. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Donor confirmed first → requester feed** — *Expected:* "Donation confirmed — A donor has confirmed the donation for your blood request." with no donor name. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Both confirmed → requester feed** — *Expected:* "Donation completed" replaces the donor-confirmed item. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Requester confirmed first → requester feed** — *Expected:* normal "accepted your request" item (no donor-confirmed item). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Donor taps confirm repeatedly** — *Expected:* one feed item; one push **[Functions]**. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Push on donor confirmation** **[Functions]** — *Expected:* requester gets "Please confirm the donation"; tap opens the request. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Push on accept / cancel / release / expiry** **[Functions]** — *Expected:* each reaches the right person only. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **FCM token missing** — *Expected:* no crash; app works; push simply absent. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Notification permission denied** — *Expected:* app still works; in-app feed still shows items. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **App reopened from a notification tap** — *Expected:* routes to the right request/chat without double-ringing. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Blood-group topic** — *Expected:* device subscribes to `all` and `bg_<group>`; a profile blood-group change resubscribes. *Actual:* · *Status:* Not tested · *Notes:*

## 9. Messages

- [ ] **No requests, no conversations** — *Expected:* "No conversations yet" + Request blood / Find donors. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **One open request** — *Expected:* "Your request is active" → View my request (that request's tracking screen) / Find donors. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Multiple open requests** — *Expected:* "Your requests are active" → View my requests (Request tab). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Past requests only** — *Expected:* "No conversations yet", Request blood. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Conversation exists (matched)** — *Expected:* row shows peer name, request context, last message, time; opens chat. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Unread message** — *Expected:* bold row, red dot, tab badge count; clears after opening. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Conversation lookup fails** — *Expected:* safe error ("Couldn't load your messages"), no raw Firebase text. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Empty-state lookup fails** — *Expected:* generic empty state with Request blood / Find donors. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Malformed conversation data (missing names / timestamps)** — *Expected:* row shows fallbacks ("Donor"), no crash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Stranger tries to read/write a chat** — *Expected:* refused by rules (also covered by `backend/rules-test`). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Send after chat closed/blocked** — *Expected:* sending disabled; a block before anyone confirmed ends the match, and that donor can't accept this person's requests again. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Very long message, also in Tamil or Hindi** — *Expected:* the box stops at 1000 letters; what fits is sent whole. *Actual:* · *Status:* Not tested · *Notes:*
- [x] **Call action on an open conversation** — *Expected:* call screen starts; mic permission asked; failure handled. *Actual:* Call page opens and rings Priya. First microphone question works; refused shows "Microphone is off" and Open settings. · *Status:* Passed · *Notes:*
- [x] **Incoming call: app open, in the background, closed, locked** — *Expected:* rings with Answer and Decline every time (section 21). *Actual:* Rings with Answer and Decline in all four states, and both buttons work from each. · *Status:* Passed · *Notes:* Second call on a locked phone was wrong on 25 Dec, fixed the same day. Real alerts still to be seen on two phones.
- [ ] **Report a message** — *Expected:* goes to `reports`; confirmation shown. *Actual:* · *Status:* Not tested · *Notes:*

## 10. Community stories

- [ ] **No stories** — *Expected:* compact empty state with a Share action. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Story exists** — *Expected:* identity shows `@username` only. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Story with no username (older post)** — *Expected:* "A donor"; never the registered name. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Post a story (text only / with photo)** — *Expected:* appears under your @username; photo compressed. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Edit own story** — *Expected:* text/topic/photo update; "edited" shown. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Delete own story** — *Expected:* confirm; story and photo removed. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Another user's story** — *Expected:* no edit/delete; Report and Hide available; "Hide posts from @username". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Hide an author, restart app** — *Expected:* still hidden (device-local). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Malformed story document (no body / bad aspect / no image_url)** — *Expected:* card renders or is skipped; no crash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Story load error** — *Expected:* friendly message by error type; Try again resubscribes. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Tab bar / header lines** — *Expected:* only one hairline under the tabs; no stacked lines. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Hidden story (`is_hidden`)** — *Expected:* not shown to members. *Actual:* · *Status:* Not tested · *Notes:*

## 11. Testimonials

- [ ] **Empty text** — *Expected:* Send disabled. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Whitespace-only text** — *Expected:* Send disabled. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **One short sentence ("Rakta Bandhan helped me find a donor.")** — *Expected:* Send enabled (with consent); accepted by Firestore. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **No minimum-word wording anywhere** — *Expected:* no "10 words" / "minimum" text in the screen or sheet. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Exactly 600 characters** — *Expected:* accepted. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **601 characters** — *Expected:* cannot be typed (the box stops at 600; the rules allow 2400 signs, since a Tamil or Hindi letter can be several). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Consent unchecked** — *Expected:* Send disabled; rules also refuse without `consent_to_publish`. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Consent checked** — *Expected:* Send enabled when text valid. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Loading state** — *Expected:* "Sending…", button disabled, no double submit. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Firebase failure on send** — *Expected:* "Could not send it. Please try again."; sheet stays; text kept. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Rules deployed?** — *Expected:* short quotes only succeed after `firebase deploy --only firestore:rules` (rule now `size() >= 1`). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Published testimonial display** — *Expected:* quotation marks, text, "— @username"; never the real name. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Published testimonial without username** — *Expected:* "— Rakta Bandhan community". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Empty list** — *Expected:* quotation-mark empty state ("No testimonials yet…"), compact, top-aligned. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Keyboard open on the sheet, 320 dp phone** — *Expected:* scrolls; Send reachable; no overflow. *Actual:* · *Status:* Not tested · *Notes:*

## 12. Donation history

- [ ] **Zero donations** — *Expected:* "Your journey", "0 donations", empty message, See who needs help; no units/people-helped/progress bar. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **One donation** — *Expected:* "1 donation" (singular); one row with certificate preview. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Multiple donations** — *Expected:* newest first; donation numbers consistent with the certificate ordinal. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Malformed donation record (no hospital / date / group)** — *Expected:* row and certificate still render with fallbacks. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Count vs list mismatch** — *Expected:* no crash if `myDonationCount` and `donation_history` differ. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Load error** — *Expected:* "Couldn't load donation history" with retry. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **My Page → Your impact (zero)** — *Expected:* "0 donations", journey message, See who needs help; no ten drops. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **My Page → Your impact (with donations)** — *Expected:* real count only; no invented metrics. *Actual:* · *Status:* Not tested · *Notes:*

## 13. Certificates

- [ ] **Preview thumbnail** — *Expected:* the real certificate design, whole, correct proportions, not distorted. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Tap thumbnail / View certificate** — *Expected:* opens the full certificate screen for that donation. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Full certificate on a small phone** — *Expected:* fits; Save/Share visible; no overflow. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Save** — *Expected:* PNG in the gallery; permission prompt handled; denied → helpful message. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Share** — *Expected:* share sheet opens with the PNG and text. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Long name / long hospital name** — *Expected:* content scales down inside the card. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Donor name unavailable** — *Expected:* falls back to "A Rakta Bandhan donor". *Actual:* · *Status:* Not tested · *Notes:*

## 14. Settings

- [ ] **Urgent-alert toggle** — *Expected:* opt-in saved on `donors/{uid}.urgent_alerts`. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Phone notification settings shortcut** — *Expected:* opens the OS app settings. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Legal pages** — *Expected:* privacy, terms, guidelines open in the reader; privacy says posts show only the @username. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Privacy sections order** — *Expected:* "What others can see" then "What others cannot see". *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Large system font (200%)** — *Expected:* no clipped text/overflow on Settings, Messages, Donation history. *Actual:* · *Status:* Not tested · *Notes:*

## 15. Network / Firebase failures

- [ ] **Offline read** — *Expected:* saved content shows; what this phone never loaded says "check your internet", never "not found" or an endless spinner. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Offline write** — *Expected:* "No connection. …"; nothing queued. Chat messages are the exception: "Sending", then sent in order. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Timeout / slow network** — *Expected:* loading state then error with retry. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **permission-denied** — *Expected:* message suggests signing in again; no raw code shown. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Missing document** — *Expected:* empty/not-found state, no crash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Partial data (fields missing)** — *Expected:* sensible fallbacks. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Airplane mode toggled while on a stream screen** — *Expected:* recovers when back online. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Firestore index missing** — *Expected:* error surfaced in logs, UI shows friendly error. *Actual:* · *Status:* Not tested · *Notes:*

## 16. Empty states

- [ ] **Request tab, no requests** — *Expected:* compact, flat (no big card). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Community, no stories** — *Expected:* compact state with Share your story. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Notifications, none** — *Expected:* simple message, no forced CTA. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Messages, none** — *Expected:* sits near the top third, not dead-centre; buttons not oversized. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Donation history, none** — *Expected:* no giant blank area. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Testimonials, none** — *Expected:* quotation-mark empty state, top-aligned. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Release build shows no invented people/stats** — *Expected:* no sample content anywhere. *Actual:* · *Status:* Not tested · *Notes:*

## 17. Duplicate actions / race conditions

- [x] **Double-tap every primary button** (sign in, register, create request, accept, confirm, send testimonial, post story) — *Expected:* single effect. *Actual:* Two to four quick taps on each named button: one code, account, request, match, confirmation, testimonial, story. · *Status:* Passed · *Notes:* Fixed on 31 Dec: a double tap on "Contact & confirm" called the requester; on "Add a testimonial" it closed the form. Check double_tap_on_screen.
- [x] **Accept from two devices** — *Expected:* one winner. *Actual:* Same donor on two phones, four races: one match, no error. Two requests at once: one won, one refused. · *Status:* Passed · *Notes:*
- [x] **Cancel while a donor accepts** — *Expected:* consistent final status, no orphan lock on the donor. *Actual:* Nine races: always cancelled in the end, donor free again, donor told "No longer open" or "Request cancelled". · *Status:* Passed · *Notes:* Fixed on 31 Dec: the "is expecting you" page now says at once that the request was cancelled. Check accepted_then_cancelled_on_screen.
- [x] **Confirm from both sides simultaneously** — *Expected:* one `fulfilled`; history written once. *Actual:* Five times, once by finger: fulfilled once, one record, one 90-day rest, thank-you page on the phone. · *Status:* Passed · *Notes:*
- [x] **Edit and delete the same story** — *Expected:* delete wins cleanly. *Actual:* Deleted on one phone while edited on the other: story gone, edit refused, nothing came back. · *Status:* Passed · *Notes:* It now says "This story was deleted." (31 Dec).
- [x] **Rapid back/forward navigation on flow screens** — *Expected:* no duplicate pushes or crashes. *Actual:* Twelve fast open-and-back rounds, triple taps, 24 tab taps: one page each, no crash, same app process. · *Status:* Passed · *Notes:*

## 18. App restart / persistence

- [ ] **Kill and reopen while signed in** — *Expected:* splash → main app, within a few seconds. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Startup ad screen with no sponsor** — *Expected:* never appears; the app goes straight on. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Kill during an open request** — *Expected:* request state restored from Firestore. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Kill during a call** — *Expected:* call ends cleanly; no ghost "on call" bar. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Hidden authors / local prefs** — *Expected:* kept across restarts. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Device rotation / split-screen** — *Expected:* no state loss or overflow. *Actual:* · *Status:* Not tested · *Notes:*

## 19. Permissions

- [ ] **Location denied (once / permanently)** — *Expected:* Find opens on the saved area and offers "Search by place instead"; nothing is stored from a fallback. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Location services off** — *Expected:* prompt to enable or manual search. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Notifications denied** — *Expected:* see section 8. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Microphone denied (calls)** — *Expected:* clear message; no crash. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Photo/gallery denied (Save certificate, story photo)** — *Expected:* helpful message; Share still works. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Camera denied (ID proof / story photo)** — *Expected:* falls back or explains. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Store-policy permissions** — *Expected:* no call-log, camera or advertising-ID permission in the installed manifest; the full-screen permission is there, for incoming calls only. *Actual:* · *Status:* Not tested · *Notes:*

## 21. Calls

- [x] **App open** — *Expected:* rings in the app; Accept; both hear each other; either one hangs up and it ends for both. *Actual:* Rang, Accept, sound both ways, either one hung up and it ended for both, microphone off. · *Status:* Passed · *Notes:* Old missed-call notes no longer cover the next call.
- [x] **App closed or in the background** — *Expected:* a banner with Answer and Decline; Answer opens the call at once, exactly one call page. *Actual:* Banner with Answer and Decline. Answer opened the call with sound; Decline told the caller. · *Status:* Passed · *Notes:* The test kit handed over the alerts, no real push.
- [x] **Phone locked** — *Expected:* a full-screen page; after Answer only the call shows until the phone is unlocked; the lock is back after the call. *Actual:* Full-screen call; after Answer only the call shows; when they call again, Answer takes the new call. · *Status:* Passed · *Notes:* Found wrong and fixed on 25 Dec: checks locked_* and answer_as_they_give_up.
- [x] **Decline, or no answer for 45 seconds** — *Expected:* the caller is told; the ringing stops; a missed-call note. *Actual:* Caller told "can't talk right now" or "No answer"; ringing stopped; the chat says "You declined a voice call" or "Missed voice call". · *Status:* Passed · *Notes:*
- [x] **Caller gives up, or their phone dies** — *Expected:* the ringing stops at once, or by itself after 45 seconds. *Actual:* Ringing and page stop at once; a dead phone stops after 45 seconds with a missed-call note. · *Status:* Passed · *Notes:* A dead caller leaves no line in the chat, only the note.
- [x] **No internet when tapping End or Decline** — *Expected:* over on this phone at once; the other side hears it within about 30 seconds. *Actual:* End: microphone off in 0.5 s, other side over after 36 s. Decline: silent, caller told once online. · *Status:* Passed · *Notes:* End tried once, Decline twice.
- [x] **Lock the phone or open another app while talking** — *Expected:* the call and the microphone stay on; the notification leads back and can hang up. *Actual:* Call and microphone stayed on; the notification led back; Hang Up worked. · *Status:* Passed · *Notes:*
- [x] **App swiped away, or the phone dies while talking** — *Expected:* the other person sees "Reconnecting…", then the call ends; no notification stays. *Actual:* Swiped: Priya told in 2 s. Died: "Reconnecting…" after 7 s, over after 37 s. No notification left. · *Status:* Passed · *Notes:* Swiped twice; phone dying once (app killed).
- [x] **Both call each other at once** — *Expected:* one call, both in it. *Actual:* Always one call with sound, and no Android question over it. · *Status:* Passed · *Notes:* Found and fixed on 25 Dec: check both_call_at_once.
- [x] **A second caller during a call** — *Expected:* they see "Busy"; this call goes on; a missed-call note. *Actual:* The second caller reads "Busy", the first call keeps its sound, the missed-call note comes after it. · *Status:* Passed · *Notes:*
- [x] **Wi-Fi to mobile data** — *Expected:* "Reconnecting…", then sound again. *Actual:* Sound went on through both switches. After 5 and 20 s without internet it came back. · *Status:* Passed · *Notes:* 60 s without internet: "Connection lost" on both sides, nothing left on.
- [x] **A normal phone call comes in** — *Expected:* ours goes on hold or ends cleanly; never both at once. *Actual:* Ours went on hold with the microphone off; the normal call stayed on; afterwards ours came back by itself. On Android 14, if this person hangs up the normal call, they tap "Resume". The other person reads "On hold". · *Status:* Passed · *Notes:* 30 December 2026, simulated phones with Android 10 to 16. Fault found and fixed that day: 2 seconds after the normal call was answered, our app could take its own call back and put the normal one on hold (seen on 10 and 16).
- [x] **One account on two phones** — *Expected:* both ring; the first answer gets the call; the other stops. *Actual:* Both rang; the first answer got the call; the other said "Answered on your other phone." · *Status:* Passed · *Notes:* Also in the same second, 3 of 3. If phone 1 is locked its Answer page stays (same cause as Caller gives up).
- [x] **Match ends, block, log out, suspension or account deletion during a call** — *Expected:* it ends for both. *Actual:* Ended for both within seconds each time; microphone off, no notification left; an open chat says why. · *Status:* Passed · *Notes:*
- [x] **Microphone, notifications or full-screen calls refused** — *Expected:* the app says what is off and opens the right setting; the caller is not left waiting. *Actual:* The page or the chat says what is off, and its button opens the right phone setting. · *Status:* Passed · *Notes:*
- [x] **Phone clock a day off; the alert arrives late** — *Expected:* a real call rings; a finished one never does. *Actual:* Rings and answers with a wrong clock; a late alert for a finished call stays silent. · *Status:* Passed · *Notes:* Found and fixed on 25 Dec: check late_push.
- [x] **Phone busy with other apps (just restarted, or during a Google Play update), Android 10 to 13** — *Expected:* the call rings, connects, is declined and ends as on any other day. *Actual:* On Android 12: rang after 5 s with the app closed; Decline (banner, locked page) and Hang up worked at once. · *Status:* Passed · *Notes:* Found and fixed on 29 Dec: a closed app didn't ring at all. Checks busy_phone and busy_phone_buttons.
- [x] **More than 4 unanswered calls in 10 minutes** — *Expected:* the server refuses and the caller is told to send a message. *Actual:* Fifth call refused: "No answer yet", leave a message or try again in 10 minutes. · *Status:* Passed · *Notes:*
- [ ] **Bluetooth headset, phone at the ear, silent mode** — *Expected:* sound goes where a normal call’s would; the screen goes dark at the ear; silent mode only vibrates. Needs real phones. *Actual:* Vibrate only vibrates, silent does neither, and the call still shows. · *Status:* Blocked · *Notes:* Bluetooth and the ear need real phones.
- [ ] **Two mobile networks (Jio ↔ Airtel)** — *Expected:* connects through the relay. Needs real phones and the Cloudflare call key. *Actual:*  · *Status:* Blocked · *Notes:* Needs real phones, two networks and the Cloudflare call key.

## 20. Release / build checks

- [ ] `flutter analyze` — *Expected:* no issues. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] `flutter test` — *Expected:* all pass. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] `git diff --check` — *Expected:* clean. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] `flutter build apk --release` — *Expected:* succeeds; install and launch on a physical phone. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] `cd backend/rules-test && npm test` — *Expected:* all rules tests pass, including the new short-testimonial test (needs the emulator, Java 21). *Actual:* · *Status:* Not tested · *Notes:*
- [ ] `cd functions && npm test` — *Expected:* unit tests pass. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Deploy checklist (only when the owner decides)** — rules (`firestore:rules`) for the testimonial change; hosting for the updated privacy page; functions after Blaze. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Legal text matches behaviour** — *Expected:* `legal_documents.dart`, hosted HTML, `PrivacyInfo.xcprivacy` and `docs/publishing/store-listing.md` agree. *Actual:* · *Status:* Not tested · *Notes:*
- [ ] **Real-device visual QA** — *Expected:* My Page → Your impact, Donation history, Testimonials (+ Add sheet), Community identity, Messages and Settings all look right on small and normal phones. *Actual:* · *Status:* Not tested · *Notes:*
