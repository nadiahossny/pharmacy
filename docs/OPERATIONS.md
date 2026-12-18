# Operations, Setup & Migration Guide

Read this guide before connecting a production backend, importing Pharmafly data, or cutting over the pharmacy counter.

---

## 1. Prerequisites & Build Commands

Requires **Flutter 3.41.4 / Dart 3.11.1**, Windows C++ desktop workload (for the counter PC), and Android SDK (min SDK 23 for the owner phone app).

From `d:\projects\pharmacy\admin_flutter`:

```powershell
# Install dependencies & verify
flutter pub get
flutter analyze --no-pub
flutter test --no-pub

# Run on Windows counter PC (development)
flutter run -d windows

# Build Windows Release (copy the entire Release folder including DLLs & data/)
flutter build windows --release --no-pub

# Build Android APK
flutter build apk --debug --target-platform android-arm64 --no-pub
```

> **Android Production Signing**: For a production APK, copy `android/key.properties.example` to `android/key.properties` and configure your private keystore. Never commit `key.properties` or `.jks` files.

---

## 2. Backend Setup (Supabase) step-by-step

> **Target Project Warning**: Always verify the exact Supabase project reference (`https://<project-ref>.supabase.co`) and inspect `supabase/all_migrations_combined.sql` before running any SQL. **Never** apply migrations to an assumed production project.

1. **Apply Migrations**: In your Supabase SQL Editor (or via Supabase CLI), run `supabase/all_migrations_combined.sql` (or the individual files in `supabase/migrations/` in exact chronological order):
   - `0001_pharmacy_orders.sql`
   - `0002_pharmacy_management_system.sql`
   - `0003_seed_pharmacy_data.sql` *(optional seed data; skip on clean production if importing real catalog)*
   - `20261024013554_secure_offline_ledger.sql`
   - `20261026090000_manual_sale_items.sql`
   - `20261026091000_counter_handover.sql`
   - `20261113000000_simplify_counter_access.sql` *(historical intermediate migration — its relaxed MFA and multi-counter rules are superseded below)*
   - `20261201000000_pharmafly_schema_and_rbac.sql` *(PharmaFly-compatible projection tables, derived report RPCs, and staff management RPCs)*
   - `20261202000000_security_hardening_mfa_counter_and_legacy_lockdown.sql` *(supersedes `20261113000000`: restores mandatory owner `aal2` MFA across all RPCs, restores single-counter authority & controlled handover, locks down legacy `public.*` patient-ordering tables/realtime, and sets `prescriptions` storage private)*
2. **Create Users & Provision Membership**:
   - In Supabase Authentication, create individual email/password accounts for the **Owner** and **Counter Staff**.
   - Insert the initial Owner row into `pharmacy_private.members` (see the commented seed template at the bottom of `supabase/all_migrations_combined.sql`). Once the Owner signs in with TOTP MFA, additional staff/owner members can be linked via **Settings → Staff & Role Access (RBAC)** (`pharmacy_upsert_member`).
3. **Configure App Connection**:
   - Open the app → **Settings (الإعدادات)** or the Login screen configuration.
   - Enter your **Supabase Project URL** and **Publishable / Anon Key** only. **Never** put a `service_role` key into the app.
4. **First Sign-In, MFA Enrollment & Counter Registration**:
   - Sign in with the **Owner** account while online.
   - On first login, the app displays a **TOTP Secret**. Add it to your authenticator app (Google Authenticator / Authy), enter the 6-digit code, and set a **6–12 digit Offline PIN**.
   - Offline authorization lasts at most **24 hours** after the last online verification (5 consecutive wrong PIN attempts wipe cached offline access and require online re-authentication).
   - Register the Windows counter PC as the single active **Counter Device** via **Counter Handover / Switch between apps** (`Workbench → Sync` or `Settings`). Remote owner devices (phone/tablet/remote PC) remain read/draft/catalog capable (`counter = false`) and cannot dispense or adjust physical stock.

> **Pre-Migration / Upgrade Procedure**: Before applying `20261202000000_security_hardening_mfa_counter_and_legacy_lockdown.sql` to an existing environment, synchronize all pending work on every device (`pending_count = 0`) and sign out / clear offline sessions on all non-counter devices so no stale local `counter: true` cache remains. (The migration fails loudly if multiple active counters still report `pending_count > 0`.) Note that `pending_count = 0` on `release_counter` is a cooperative client-reported guardrail because the server cannot inspect an offline client's local SQLite outbox, whereas `pharmacy_apply` enforces `d.counter = true` under the pharmacy lock and rejects any post-release physical command from a released device (`42501`).

---

## 3. Security, Storage & Backup Boundaries

- **Local SQLite Encryption Scope**: The local Drift/SQLite database encrypts record and outbox JSON payloads with AES-256-GCM (`Vault`), while table names, opaque IDs, record kinds, and sync states remain unencrypted SQLite columns for indexing. Enable **OS full-disk encryption (BitLocker)** on the Windows counter PC.
- **Unattended Cloud Backups**: The app writes daily encrypted `.pharmacy` backups to the configured local/external folder only while the owner counter app is open. Unattended cloud database backups require a separate owner maintenance tool or scheduled Supabase database backups / Point-in-Time Recovery (PITR).

---

## 4. Migrating Data from Pharmafly

Go to **Workbench (الفواتير والإدارة) → Imports (استيراد)** and import your `.xlsx` or `.csv` files in this **strict order**:

1. **Product Catalog (`products` / قائمة الأصناف والباركود)**
   - **Required columns**: `name`, `price` (base-unit price), `pack_units` (base units per pack). Optional: `barcode`, `source_id`, `strength`, `manufacturer`.
   - *Rule*: Creates catalog definitions only—does **not** add stock quantities.
2. **Supplier Directory (`suppliers` / بيانات الموردين)**
   - **Required columns**: `source_id`, `name` (+ optional `phone`, `address`).
3. **Customer Directory (`customers` / بيانات العملاء)**
   - **Required columns**: `source_id`, `name` (+ optional `phone`, `address`).
4. **Opening Stock & Batches (`stockSnapshot` / جرد المخزون والتشغيلات)**
   - **Required columns**: `name`, `price`, `pack_units`, `quantity` (non-negative base units), plus verified `batch_number`, `expiry_date` (`YYYY-MM-DD`), and `cost`.
   - *Rule*: Run **before** live trading. Batches without an expiry date are quarantined from sale until updated.
5. **Opening Balances (`openingBalances` / أرصدة افتتاحية)**
   - Establish verified outstanding customer/supplier balances after importing their directories.
6. **Historical Sales Archive (`history` / تقرير مبيعات قديم)**
   - **Required columns**: `reference`, `party_id`, `party_type` (`customer` or `supplier`), `amount`, `date` (`YYYY-MM-DD`).
   - *Rule*: Searchable archive only—does not alter stock or current balances.

---

## 5. Backups, Recovery & Cutover Rules

- **Manual Encrypted Backup**: In **Workbench → Backups (النسخ الاحتياطي)**, export an encrypted backup file with a strong recovery password and store it on an external drive/cloud.
- **Daily Counter Backup**: Configure a folder on an external USB drive on the counter PC. While the counter app is open, it writes daily encrypted backups automatically.
- **Monthly Restore Drill**: Always test restoring a backup onto an **empty** database before production cutover and once a month afterward—never overwrite the active working database during a drill.
- **Counter Handover**: If moving counter duty to another PC, use the **Counter Handover** flow in `Workbench → Sync` or `Settings` after syncing all pending operations (`pending == 0`).

---

## 6. Owner-Run Acceptance Gates (Unverified)

Production readiness remains **unproven** until the pharmacy owner executes and verifies all of the following gates against the intended target environment:

1. **Intended Supabase Project & Live Verification**: Target project verified, `supabase/all_migrations_combined.sql` applied cleanly, `supabase/verify_security_hardening.sql` executed with expected results (including inspecting every policy on `storage.objects` to confirm no preexisting broad policy such as `WITH CHECK (true)` permits access to `prescriptions`), and live RLS/RPC behavior (owner `aal2` MFA, cross-pharmacy isolation, single-counter lock, and disabled legacy `public.*` / `prescriptions` endpoints) tested against the live project.
2. **Account & Counter Isolation**: Separate Auth accounts provisioned in `pharmacy_private.members`, only one physical Windows PC registered as `counter = true`, and remote devices confirmed unable to dispense offline or online.
3. **Hardware Verification**: USB barcode scanner, 58mm/80mm thermal receipt printer, and external backup drive verified on the counter PC.
4. **Real Pharmafly Export & Reconciliation**: Real `.xlsx`/`.csv` exports imported and reconciled against physical stock counts and party balances.
5. **Backup Restore Drill**: Encrypted backup created from working data and restored cleanly into an empty database.
