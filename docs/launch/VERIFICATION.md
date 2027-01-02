# Verification record, 2027-01-02

Source: the working folder that became the commit after `6fceb23`, tested as the branch `testing`. Everything ran on GitHub's machines with simulated phones and local Firebase emulators, with the live addresses blocked. The Cloudflare Worker went live during the night (see the end); nothing else was deployed before this commit.

## 2 January 2027, afternoon: 2 units, and a button that copies the code

- One request asks for 1 or 2 units (`kMaxUnits`; the rules refuse more). The sign-in email has a "Copy code" button that opens raktabandhan.com/code, because mail apps run no scripts; the code follows a #, which browsers never send to a server.
- Checked on GitHub before the release: CI 8 of 8 (run 53273582672), phone checks 9 of 9 (run 53273582782: asking for blood by hand on Android 10, 14 and 16; every page on a small phone with the largest text; two journeys). The copy button was pressed in Chrome under the website's own Content-Security-Policy.
- Live, after the owner's yes: the website, `requestLoginCode` and the Firestore rules. Not seen yet: the email in a real inbox.
- Earlier the same day the live database was emptied of test data at the owner's request.

## Code checks (CI run 53155996780, all 8 jobs passed)

| Check | Result |
|---|---|
| Flutter analyzer and app tests | No issues; 186 pass (190 after the fix below) |
| Firestore and legacy Storage rules | 137 pass |
| Functions unit tests | 38 pass |
| Functions emulator smoke, sign-in smoke | Pass |
| Edge Worker | 27 pass |
| Website | 12 pass, build without errors |
| Admin types, lint, build | Pass, 7 lint warnings |
| Store build (`flutter build appbundle --release`, native Google Maps) | Built, 92.8 MB, without the owner's signing and map keys; permissions audited |

## The app on simulated phones (run 53155996751)

129 phones, 660 checks: the 42 call checks on Android 10, 11, 12, 13, 14, 15 and 16; everything else on 10, 14 and 16. A failed check gets one more try on a freshly started phone.

| Part | Script |
|---|---|
| Calls: open, in the background, closed, locked, offline, during a normal phone call | `tool/call_states_test.py` |
| Two people in the same second, no internet at the buttons, no location | `tool/app_states_test.py` |
| The cases of `EDGE_CASES.md` | `tool/edge_cases_test.py` |
| Somebody new, with the app as people get it | `tool/newcomer_test.py` |
| Four journeys: account, donor, requester, engagement | `tool/journey_test.py` |

- 653 passed, 34 of them only after a second try; nine simulated phones froze and were started again. The app never crashed.
- 7 did not pass. One was a real fault: on a phone without a camera app, "Take a photo" sometimes said nothing (3 of 32 tries on one Android 14 phone), because the photo plugin sometimes reports "no camera app" as "cancelled". The app now asks Android itself (`NativeCall.hasCamera`, `widgets/pick_photo.dart`), with an app test and a phone check that presses it nine times. The other six were faults of the checks or of the simulated phone: the check looked too slowly (1), a second try met what the first had left behind (2), Google's photo picker has a new layout (2), and the simulated mobile network lost the call (1). Corrected and repeated: all passed (runs 53169574309, 53173681577 and 53178085280).

## Changed after that run, and tested again

- **A donor who is helping somebody is not shown as available** (`updateListing` in `functions/src/accounts.ts`), and My Page says why. Unit test, emulator smoke test, and `helping_donor_not_in_find` and `available_switch` on the phones.
- **The emergency contact page has a Call button** that opens the phone's dialler with the number saved there. App test, and `emergency_contact` on the phones. The guard that no screen may dial a person's number has this one exception, allowed by the owner.
- **"Take a photo" without a camera app**, as above.

Run 53178085280 repeated everything except the full call set on Android 10, 14 and 16 (90 phones, 375 checks): 372 passed. The three that did not were `available_switch` on each version: the check did not know yet that somebody who is helping stays hidden, and My Page did not say so. Both corrected; run 53186466079 (18 phones, 36 checks, with every page at the largest text) passed in full, two of them after a second try: once the phone's own keyboard had changed a word, once the check most likely missed a message that shows for four seconds. CI run 53186466160 on the same code: all 8 jobs passed, with 190 app tests, 137 rules tests and 39 functions tests. The full call set was not repeated, as nothing in calls changed.

Before this, six testers, each using the app in a different way, went through it from 28 December to 1 January on a simulated Android 14 phone with a second and a third person in a browser. What they found is fixed, each with a test.

## Not tested

- Two real phones: sound, Bluetooth, push delivery, the camera, battery savers of phone makers.
- The live project: no real email, push or photo was used. The call relay was tried on its own with its live key (UDP, TCP and TLS), not in a call between two phones.
- iPhone: never.
- "Photo storage and call relay" answer "not set up yet" in test builds.

## Still to do before people get the app

The Cloudflare Worker is live since 2 January 2027 (version `e4d228bb`, then the new relay key). The rules, the functions and the admin console followed the same night, after commit `97d1689`, with the owner's yes:

| Part | Result |
|---|---|
| Firestore rules and indexes | Live; the 45 indexes already matched; a caller who is not signed in gets 403 everywhere but on `config/app` |
| Functions | All 18 live, `onStoryCreated` is new; the five callables answer from our code (no 403) |
| Admin console | Live, still `noindex`, its `/legal/` addresses lead to raktabandhan.com |
| raktabandhan.com | Published by the push; privacy, terms and guidelines show version 1.5 |

Nobody signed in to the live app for this.
 The doctor's and the lawyer's approvals, the Play account and the two-phone test are the owner's.

# Verification record, 2026-10-02

Source: branch `feat/prelaunch`. Upstream `origin/master` at `0e19c5d` is included. New UI layouts/assets were preserved; the owner approved wiring missing actions.

## Local checks

| Check | Result |
|---|---|
| Full `bash tool/preflight.sh` | Passed |
| Flutter analyzer | No issues |
| Flutter tests | 62 pass; the login tests also pass with `--dart-define=EMAIL_CODE_LIVE=true` (12 pass) |
| Real app on an Android emulator (Firebase auth + Firestore emulators, this repo's rules) | Donor journey passes: sign up → simulated email check → register → phone-check simulation → accept a request → in-app call → both confirm → rest period + record → certificate → Find → Community. The requester, account and community/support journeys in `integration_test/` were not completed (unverified). |
| Functions unit tests | 27 pass |
| Functions emulator smoke | Login/review, accounts, jobs, support and 410-record migration/search/cursor checks pass |
| Edge tests and dry-run bundle | 23 pass; bundle succeeds |
| Firestore/legacy Storage rules | 73 pass |
| Admin types/build/lint | Pass, including follow-up document-ID mapping check |
| Release APK | Built and signature-verified; see the section below |

Smoke tests used `demo-rakta-bandhan` emulators. No real email, SMS or push was sent. Production Firebase was not mutated. The existing admin lint/chunk-size and local SDK/Kotlin migration warnings remain; all listed checks exit zero.

## APK for owner testing

Local path: `X:\BloodBankkk\build\RaktaBandhan.apk` (a copy of `build\app\outputs\flutter-apk\app-release.apk`; the older `build/RaktaBandhan-demo.apk` is obsolete: it contained the demo layer, now removed).

- Build: `flutter build apk --release` (`EDGE_URL` defaults to the live Worker)
- Package: `com.raktabandhan.app`, version `1.0.0` (code 1).
- Minimum Android API: 24. Target API: 36.
- Size: 111,956,510 bytes (106.8 MiB).
- Signature: APK v2 verification passes.
- SHA-256: `32c4deac019dbe697602f89e88a552d6997d52bad8efd3c1b93ae2430ef8a2b3`.
- Permissions audited: no `AD_ID`, `USE_FULL_SCREEN_INTENT`, `CALL_PHONE`, call-log or camera foreground-service permission. The compiled app contains no demo or sample strings; its one simulation is labelled "Simulation".
- Sign-in is email + password (free plan); the email check after sign-up is a labelled simulation (code `123456`). It needs Email/Password switched on in the Firebase console, and the rules and indexes in this repo deployed to the live project: see [Spark now](SPARK_NOW.md). The phone-number check after registration is a labelled simulation (code `246810`).

Use the normal Flutter release command after tests. On this SDK, skipping package setup with `--no-pub` left a generated integration-test plugin entry and failed Android compilation; the normal command regenerated the release plugin setup and built successfully. Generated registrant noise was restored before committing.

The artifact and logs in `build/checks/` are ignored local outputs. Code/docs are committed, and the working tree was clean before this verification record. No push or deployment was performed; stash/backup snapshots were retained.

## Remaining owner work

Device testing, domain/account provisioning and deployment remain owner tasks. Follow [external connections](EXTERNAL_CONNECTIONS.md) and [the deploy runbook](DEPLOY_RUNBOOK.md). The emailed sign-in code and push delivery remain pending Blaze and a verified sender, per [accepted decisions](DECISIONS.md); until then sign-in is email + password. Production acceptance follows the owner's Firebase deployment. Legal approval/signing/store setup also remains owner-provided.
