# External connections

The agent builds the clients and server code locally. The owner creates accounts, provides credentials privately, deploys and tests the connections. Nothing in this checklist confirms a live connection. See [activation inputs](ACTIVATION_INPUTS.md) for the exact information and secret destinations, including the first-deploy secret bindings.

| Connection | Owner setup | Configuration | Current activation |
|---|---|---|---|
| Firebase | Keep the existing project; create an Auth admin plus `admins/<uid>`; deploy rules/indexes | Existing client config; no secret key in the app | On Blaze; rules, indexes and functions deployed (redeploy after each change). Members sign in with the emailed code, the two consoles with email + password |
| Cloudflare photos | Existing private Standard R2 bucket `bloodbank`; deploy `edge/` | `EDGE_URL` in Flutter, `VITE_EDGE_URL` in admin; exact `ALLOWED_ORIGINS` | Live: `rakta-bandhan-edge.raktabandhan.workers.dev` |
| Cloudflare TURN | Create a TURN Server key in Realtime > TURN Server; put `TURN_KEY_ID` and `TURN_API_TOKEN` into Worker secrets | Never place the TURN API token in an app or `.env` committed to Git; RealtimeKit/SFU tokens do not work | **Set again on 2 January 2027** with a new key (the old one is deleted). Checked the same day with the key the live Worker holds: Cloudflare accepts it, and data went through the relay both ways over UDP, TCP and TLS. Still to check: a call between two real phones on two mobile networks |
| Resend | Buy and verify a domain, create API key and SMTP sender | Functions `SMTP_URL` secret and verified `MAIL_FROM` | Live since 2026-12-24 from `no-reply@raktabandhan.com`; the free plan sends 100 emails a day |
| App Check | Register Play Integrity/release SHA-256, Apple provider and web reCAPTCHA | Web public site key; console debug tokens; enforcement stays off until verified | Owner registration pending |
| Push | Enable Cloud Functions on Blaze and verify Android/iOS configuration and device permissions | Firebase Messaging configuration and per-user private device tokens | Deployed; needs a check on real phones |
| Phone ownership | Meta business account, then `scripts/setup-whatsapp.mjs` | `config/features.whatsapp_enabled`, `phone_required` | WhatsApp codes built, switched off; numbers stay unverified |
| LocationIQ | Create key; restrict it as supported by provider | `--dart-define=LOCATIONIQ_KEY=<key>` (see `geo_config.dart`) | The owner decided on 2 January 2027 to start on the free public service (Nominatim). Its rules don’t allow search-as-you-type in a public app, so it may refuse us: address search then finds nothing, while GPS and the map pin keep working. Adding a key needs a new app version |
| Google Maps | Restrict Android key by package and release SHA-1; enable native Maps SDK | `MAPS_API_KEY` in ignored `android/local.properties`; `--dart-define=GOOGLE_MAPS=true` | Optional; OSM fallback available |
| Store publication | Owner Play Console/Apple accounts, signing material, legal approval/contact details | Private signing config; `docs/publishing/` | Owner pending |

Follow the [complete Cloudflare walkthrough](CLOUDFLARE_SETUP.md) to create the TURN Server key and to deploy the Worker after a change. No D1 database or Firebase key on Cloudflare is needed under the accepted plan.

Public client configuration identifies the project; server keys grant privileges and must stay in secret stores. Native app defines are recoverable from binaries: never put Resend, TURN API or service-account credentials there.
