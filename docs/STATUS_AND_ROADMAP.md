# System Status & Roadmap

This document summarizes what is already built and verified in the Pharmacy Management System (`admin_flutter` + `supabase`), and what remains to be done by the owner before switching from Pharmafly to live production.

---

## 1. What Is Completed (Ready in Code)

### Core Architecture & Security
- **Encrypted Local Ledger (`Drift` / `SQLite`)**: Every sale, purchase, batch movement, payment, return, and audit event is committed atomically on the local device before printing or syncing.
- **Role & Device Enforcement**:
  - **Counter Device (Windows)**: Authorized to dispense stock, complete POS sales, receive physical goods, and work offline for up to **24 hours** using a 6–12 digit local PIN.
  - **Owner Access (Windows or Android)**: Requires TOTP Authenticator MFA (`pharmacy_access` RPC). Can manage catalog, create purchase drafts, record refunds/expenses, reconcile cash, and review reports remotely.
  - **Counter Handover**: Supports controlled device switching (`20261026091000_counter_handover.sql`).
- **Safe Demo Mode**: Available directly from the login screen using an isolated demonstration database; production never falls back to demo data on error.

### Implemented Workflows
- **POS Checkout (`CheckoutScreen`)**:
  - Barcode/name/active-ingredient search, unit/pack switching, manual sale items (`20261026090000_manual_sale_items.sql`), item discounts (`F4`), invoice discounts (`Shift+F4`), credit/deferred sales linked to a named customer, checkout confirmation (`Ctrl+Enter`), and thermal receipt printing (58mm / 80mm) with safe reprinting.
- **Inventory, Batches & Shortages**:
  - FEFO (First-Expired, First-Out) batch allocation, expiry blocking (missing or expired batches cannot be dispensed), product movement ledger, and automated shortage calculations with one-click purchase draft creation.
- **Purchases & Returns (`WorkbenchScreen`)**:
  - Two-stage purchasing: **Draft / Order confirmation** (does not change stock) vs. **Physical Receipt** at the counter (verifies invoice reference, batch, expiry, cost, and bonus units).
  - Linked customer and supplier returns tied to original invoices, plus remote return requests confirmed physically at the counter.
- **Cash, Accounts & End-of-Day Reconciliation**:
  - Customer collections, supplier payments, refunds, expenses, and daily physical cash count reconciliation.
- **Migration & Data Transfer Wizard (`ImportService`)**:
  - CSV/XLSX column mapping, duplicate/alias resolution, save-for-later review, and strict separation between catalog, opening stock, directories, opening balances, and searchable historical archives.
- **Encrypted Backups & Trial Queue**:
  - Password-encrypted local backup/restore, automatic daily counter backups to an external drive, and a trial-mirroring queue to cross-reference Pharmafly transaction IDs during parallel testing.

---

## 2. What Is Left To Do (Owner Action Checklist)

| # | Task | Status | Action Needed |
| :- | :--- | :--- | :--- |
| **1** | **Supabase Production Project** | Pending / Unverified | Inspect and confirm the intended Supabase project, apply `supabase/all_migrations_combined.sql` (or `supabase/migrations/` in order from `0001` through `20261202000000_security_hardening_mfa_counter_and_legacy_lockdown.sql`), and verify live RLS/RPC/MFA behavior. See [OPERATIONS.md](./OPERATIONS.md). |
| **2** | **Provision Accounts & Counter Device** | Pending / Unverified | Create individual Auth users in Supabase for the Owner and Counter staff, assign roles in `pharmacy_private.members`, sign in on the Windows PC, enroll Owner TOTP MFA, set an offline PIN, and activate the single counter device. |
| **3** | **Android Release Signing Key** | Pending / Unverified | Copy `admin_flutter/android/key.properties.example` to `key.properties` and point it to your private `.jks` keystore before building a release APK (keep keys out of git). |
| **4** | **Hardware Verification at Counter** | Pending / Unverified | Test the USB barcode scanner, 58mm/80mm thermal receipt printer, and external USB drive for daily encrypted backups on the pharmacy Windows PC. |
| **5** | **Pharmafly Export & Reconciliation** | Pending / Unverified | Export real `.xlsx`/`.csv` files from Pharmafly and import them in the exact order listed in [OPERATIONS.md](./OPERATIONS.md#4-migrating-data-from-pharmafly). Verify stock counts and party balances against physical counts. |
| **6** | **Backup Restore Drill** | Pending / Unverified | Create an encrypted backup and test restoring it onto an **empty** database before going live. |
| **7** | **Parallel Trial Run** | Pending / Unverified | Run the app alongside Pharmafly for a trial period using the **Mirroring Queue** (`Workbench → Sync`) to link references and verify daily cash/stock totals match 100% before final cutover. |
