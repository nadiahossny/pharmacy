# Pharmacy counter and owner app

Flutter application for a single Windows pharmacy counter and Android owner access. Uses Provider, an encrypted Drift/SQLite ledger, and authenticated Supabase command APIs. Arabic and English UI; bundled Cairo fonts; blue and muted orange palette.

Checkout saves the invoice, payment, batch movements, audit event and retry command in one local transaction before printing. Cloud posting validates permissions and document versions. Remote physical changes become counter-confirmed drafts. Production never substitutes demonstration records after an error. A separate demonstration database is available from the login screen.

Implemented workflows include CSV/XLSX review and import, aliases and duplicate decisions, purchases with batches and bonus units, linked returns, discounts, accounts, cash reconciliation, shortages, photo-assisted drafts, private attachments, encrypted backup/restore, and a legacy-mirroring trial queue. Actual Pharmafly feature parity remains subject to the owner's workflow checklist and real exports.

## Run and verify

Requires Flutter 3.41.4 / Dart 3.11.1, Windows C++ tooling or Android SDK (minimum Android 23).

```powershell
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter run -d windows
flutter build windows --release --no-pub
flutter build apk --debug --target-platform android-arm64 --no-pub
```

Distribute the entire Windows Release directory, including DLLs and data. Android debug APKs are development previews. For private production release, configure an owner-controlled signing key using `android/key.properties.example`; a release deliberately refuses debug signing. Keep signing keys outside source control.

The pdf, image, xml and archive libraries are pinned to a mutually compatible Dart 3.11 dependency set. Kotlin runs in-process without incremental compilation to avoid Windows cross-drive cache/source issues.

## Setup and rollout gates

Read [the operations guide](../docs/OPERATIONS.md) before configuring a backend or importing data. No intended production Supabase project or real Pharmafly backup has been verified. Do not run migrations against an assumed project.

The app accepts only a public publishable/anon key. Individual accounts, provisioned membership, a registered counter device with protected device proof, and owner TOTP MFA are required. Privileged database keys never belong in the app. Previously verified offline authorization lasts at most 24 hours.

Synchronization downloads entity changes using a persisted cursor; unchanged inventories are not repeatedly downloaded. Remote status displays the counter's heartbeat and pending count, in addition to this device's cloud sync time. Counter-offline stock remains provisional.

Daily local backups run while the configured owner's counter app is open. Independent unattended cloud backups use the separate owner maintenance tool described in the operations guide. Restoration, hardware, real account isolation, migration reconciliation and workflow acceptance must pass before real cutover.

The customer website is deferred and disabled by default. This release requires no paid AI or app-store publication. Provider quotas and actual migration size remain feasibility gates; free hosting is not a guarantee of production availability.
