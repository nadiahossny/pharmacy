# AGENTS.md — PharmaSys (pharmacy management system)

> **ملخص بالعربي:** ده تطبيق صيدلية اسمه PharmaSys (بديل لبرنامج PharmaFly بس أونلاين وأسهل). الواجهة Flutter في `admin_flutter`، والسيرفر Supabase في `supabase`. صاحبة المشروع نادية بتكتب فرانكو/عامية مصري، فرد عليها بالعامية المصرية. هي اللي بتشغّل ملفات الـ SQL بنفسها من Supabase dashboard — متشغّلش أي حاجة على السيرفر من غير ما تقولها. متعملش commit أو push غير لما تطلب. الموعد المهم: التطبيق لازم يبقى جاهز لوالدها (صاحب الصيدلية) يوم التلات 15 ديسمبر 2026، والخطوات في `خطوات_يوم_التلات.md`.

This file is the handoff for any AI coding agent (Google Antigravity, etc.) taking over from Claude. Read it fully before changing anything. Last updated 2026-12-13.

---

## 1. People and how to work with them

- **Owner of the project:** Nadia (GitHub `nadiahossny`). She writes Franco-Arabic / Egyptian Arabic. **Reply in Egyptian Arabic**, short and clear.
- **End user:** her father, who owns the pharmacy. He uses **one owner account on up to 3 devices** (himself or a trusted assistant), plus cashier staff.
- She has limited time and AI usage. Work lean: do the asked thing, test it, explain in a few lines.
- **She runs all Supabase SQL herself** in the Supabase dashboard SQL editor. You write the migration file; she pastes and runs it. Never assume a migration is live until she says "done".
- **Do not commit or push** unless she explicitly asks. The GitHub remote `https://github.com/nadiahossny/pharmacy` is **behind** the local folder `D:\projects\pharmacy`; she wants to push only when the work is finished.
- The app is used in a real pharmacy from 2026-12-15. Barcode scanning, sales invoices, returns, and shortages (النواقص) + supplier offers must be flawless. Treat those paths as critical.

## 2. Repo layout

```
D:\projects\pharmacy
├── admin_flutter/          Flutter app (Windows desktop is the main target; Android APK too)
│   ├── lib/core/           session_controller.dart (auth, PIN unlock, counters, MFA), supabase_service.dart, app_theme.dart, localization.dart
│   ├── lib/data/           ledger.dart, pharmacy_repository.dart, local_database.dart, pharmacy_rules.dart,
│   │                       pharmafly_importer.dart, offer_matcher.dart, catalog_search.dart, shortage_report.dart, document_labels.dart ...
│   ├── lib/views/          pos_screen, checkout_screen, shortages_screen, smart_shortages_view, supplier_offers/,
│   │                       pharmafly_import_screen, settings_screen, session_gate, staff_management_section ...
│   ├── lib/widgets/        adaptive_scaffold (desktop sidebar vs phone shell), tap_card, table_style, owner_mfa_dialog, quick_unlock_panel ...
│   └── test/               ~30 test files (223 tests passing as of 2026-12-13)
├── supabase/
│   ├── migrations/         SQL migrations (CRLF line endings — keep them CRLF)
│   ├── functions/          Edge functions: parse-invoice, parse-offers (Gemini vision OCR; GEMINI_API_KEY is a server secret)
│   ├── tests/              multi_counter_sim*.sql (run on a local Postgres)
│   ├── reset_keep_owner.sql   wipe data but keep the owner account + settings (go-live step 0)
│   └── all_migrations_combined.sql, apply_pending_to_live.sql, verify_security_hardening.sql
├── docs/                   OPERATIONS.md, STATUS_AND_ROADMAP.md, USER_GUIDE.md
├── build_release.bat       Windows release build (see §4)
├── .env.example            SUPABASE_URL + SUPABASE_PUBLISHABLE_KEY (real .env is git-ignored)
├── خطوات_يوم_التلات.md      Tuesday go-live checklist (Arabic)
└── تقرير_الإصلاحات.md        Arabic report of recent fixes
```

Real PharmaFly export data lives in `D:\projects\pharmacy data` (real data from the father's pharmacy, ~2 months old, last invoices around 2026-10-25). Do not commit it.

## 3. Architecture

### 3.1 Client (Flutter, `admin_flutter`)
- Arabic RTL UI. App name is **PharmaSys** everywhere (Windows exe = `PharmaSys.exe`). Icons come from `lib/widgets/pharma_sys_logo.dart`.
- **Offline-first.** Each device keeps a local encrypted SQLite cache (`lib/data/local_database.dart`, file `%APPDATA%\PharmaSys\pharmacy-*.sqlite` on Windows). It caches plaintext by ciphertext and tracks changed ids, so `PharmacyRepository.reload()` is **incremental** and keeps the products list identity when nothing changed (this was the lag fix; don't regress it with full reloads).
- Every change is a **command** built in `lib/data/ledger.dart` and sent to Supabase. Money is stored as integer **piastres** (`piastres()` rejects more than 2 decimals).
- Screen sizing: phone = width < 950 → phone shell with bottom nav (الرئيسية/البيع/النواقص/الصلاحية/المزيد); landscape height < 520 → NavigationRail. Desktop = sidebar.

### 3.2 Server (Supabase, ledger/commands model)
- Private schema **`pharmacy_private`** (not exposed through the REST API). Core tables: `commands` (append-only ledger of client commands), `entities` (current state: kinds `product`, `document`, `supplier`, `customer`, `draft`, `mirror`, `attachment`), `members` (user ↔ pharmacy + role), `devices`, `pharmacy_settings` (e.g. `max_counters`).
- Clients only call **`public.*` RPC wrappers** (security definer) such as `pharmacy_apply`, `pharmacy_snapshot`, `pharmacy_access`, `pharmacy_health`, `pharmacy_usage`, `pharmacy_list_members`, `pharmacy_upsert_member`, `pharmacy_report_shortages`, `pharmacy_report_expiry_grouped`, `pharmacy_free_counter_slots`.
- `pharmacy_private.apply` is a wrapper → `apply_core`. If a stock command is stale (another counter sold meanwhile), `rebase_stock_command` rebases it server-side instead of rejecting it.
- `sync_projection` writes `pharmafly_*` report tables. It is wrapped so a report-table error **never rejects a ledger command**, and those report columns are unbounded `numeric` (fixed an overflow).
- Roles: `owner` sees everything; cashier staff are limited (e.g. only their own sale/return/payment documents). Owner actions require MFA (aal2), see §5.
- Edge functions `parse-invoice` / `parse-offers` do OCR of supplier invoices/offer sheets with Gemini.

### 3.3 PharmaFly import
- `lib/data/pharmafly_importer.dart` + `views/pharmafly_import_screen.dart` read PharmaFly Excel/CSV reports (items, stock, expiry batches, sales...). Quirks are covered by `pharmafly_report_quirks_test.dart`, `real_pharmafly_*_test.dart`.
- Import **upserts by a deterministic id derived from the PharmaFly item/sale code**, so re-importing does not duplicate products or sales. BUT items removed from PharmaFly, and expiry batches missing from a new expiry report, keep their old stock. Therefore a clean re-import = run `supabase/reset_keep_owner.sql` + delete the local sqlite on the owner device first.
- Only ~1,624 of 22,644 catalog items have stock in the current data. Zeros are real, not a bug.
- Known local-only by design: the PharmaFly *preview* reports and shortage edits made in that preview.

## 4. Build and test

- **Flutter 3.41.x** (3.41.9 used for tests). Dart SDK ^3.11.1. Newer Flutter may break pinned packages.
- `cd admin_flutter && flutter pub get && flutter analyze && flutter test`. A few SQL-contract tests read `../supabase`, so keep the folder structure.
- **Windows release:** double-click `build_release.bat` → clean, pub get, `flutter build windows --release` (adds `--dart-define-from-file=..\.env` if `.env` exists, otherwise the publishable key is typed into Settings on each device), then copies the output to `Desktop\PharmaSys`. Copy that whole folder (DLLs + `data/`) to each device.
- **Android APK:** needs `admin_flutter/android/key.properties` + a `.jks` keystore (template `key.properties.example`, keystore kept outside the repo, e.g. `C:/owner-keystores/`). `app/build.gradle.kts` throws without them. **Never commit key.properties or the .jks.** `desktop_drop` is pinned to `^0.8.4` (0.8.0–0.8.3 break Android; 0.9.x needs Flutter ≥ 3.47).
- **Secrets:** `.env` holds only the Supabase URL + **publishable/anon** key. Never put a service_role key in the client. `.env`, `.env.*` (except `.env.example`), `.qa_tmp/`, `build/` are git-ignored.

## 5. Business rules (do not change without asking Nadia)

1. **Expiry:** stock with no expiry date is flagged "تاريخ صلاحية غير محدد" (needs review) but **can be sold**. Only stock **confirmed expired** (expiry < today) is hard-blocked.
2. **Zero stock:** items with zero stock can still be sold with a **cashier override** (confirmation).
3. **Multiple counters:** up to **3 counters per pharmacy** (`pharmacy_private.pharmacy_settings.max_counters`). A device auto-claims a slot on sign-in. No single "active cashier" lock: 2–3 devices sell at the same time. Slots not seen for **10 minutes are freed automatically**; the owner also has a button «تفضية أماكن الأجهزة المقفولة» (RPC `pharmacy_free_counter_slots`).
4. **Owner MFA:** Authenticator code is asked **once per device**, then remembered (the verified aal2 session is saved for quick PIN unlock). Asked again only on a new device, a removed device, or a fresh email/password login. An MFA refusal (error 42501 "authenticator") must **not** lock the app: show `OwnerMfaBanner` / `showOwnerMfaDialog` instead.
5. **Search order:** exact barcode match → in stock → zero stock → expired only. Zero-stock items stay searchable. Scanner Enter picks an exact barcode first (tolerates leading zeros UPC/EAN); unknown barcode shows an Arabic message and clears the box.
6. **Archive vs delete:** "delete" a product = **archive** (ledger history kept). Owner only. Product table rows open the product to review/edit/archive.
7. **Cost sanity:** a cost above **2× the selling price** is treated as a typo and estimated instead (PharmaFly has a few such items, e.g. LIPANTHYL SUPRA).
8. **Shortages + supplier offers (core feature):** shortages list (النواقص, `shortages_screen.dart`, `smart_shortages_view.dart`, `shortage_report.dart`) and matching each shortage item to the best supplier discount offer (`lib/data/offer_matcher.dart`, screen مقارنة عروض الموردين in `views/supplier_offers/`).
9. **Returns:** `postReturn` quantity is in **BASE units**. The return form multiplies the entered quantity by the line's `unit_size`.
10. **UI rules:** no raw English keys or ISO dates in the UI (titles from `document_labels.dart`). KPI cards are clickable (`TapCard`). One table style from the theme (`dataTableTheme`, `widgets/table_style.dart`). One title per screen (pages opened with `openPharmacyPage` already have a title bar). Global `ErrorWidget.builder` = no red error screen.
11. **Test/demo mode removed from release:** "وضع التجربة / بيانات اختبار شاملة" (sandbox) shows only under `kDebugMode`. Demo mode is never saved; restart returns to real data.

## 6. Migrations

All files in `supabase/migrations/` use **CRLF** line endings. Nadia applies them by pasting into the Supabase SQL editor.

| Migration | Status |
|---|---|
| 0001 … 20261205000000_supplier_offers_comparator.sql | applied |
| 20261212000000_sell_undated_and_counter_override.sql | applied |
| 20261212100000_multi_counter_and_stock_rebase.sql | applied |
| 20261212200000_projection_numeric_overflow.sql | applied |
| 20261213000000_free_stale_counter_slots.sql | applied (Dec 15) |
| **20261217000000_purchase_edit_and_void.sql** | **NOT applied yet** — Nadia must run it before editing/cancelling posted purchase invoices (otherwise those edits stay stuck in the outbox as «Unsupported command»). Tested on local Postgres 18 via `supabase/tests/purchase_edit_sim.sql` + `purchase_edit_sim_cases.sql`. |
| **20261218000000_reuse_cancelled_purchase_number.sql** | **NOT applied yet** — run after the file above; lets a voided purchase invoice number be re-entered for the same supplier. |

When you add a migration: new timestamped file, idempotent (`create or replace`, `if not exists`), CRLF, then tell her exactly which file to paste.

## 7. Go-live, Tuesday 2026-12-15

Checklist: `خطوات_يوم_التلات.md` (also in project files `handover/`). Summary:
0. Run `supabase/reset_keep_owner.sql` (keeps owner + settings, removes staff and data) and delete `%APPDATA%\PharmaSys\pharmacy-*.sqlite` on the owner device.
1. Export a **fresh** PharmaFly report set and import it.
2. Install the release build on the 3 devices, link Authenticator on the father's phone.
3. Add staff, then test a sale, a return, a shortage, and an offer match.

## 8. Known gaps

- On phones, only the smart shortages view has a card layout. Other wide tables (offers comparator, reports, inventory) are still DataTables on small screens.
- Pharmacy name/phone/address are **local per device** (prefs), not synced. Set them on each device.
- PharmaFly preview reports and their shortage edits are local-only.
- The stale-slot migration (§6) is not verified in a release build yet.

## 9. Ground rules for agents

- Run `flutter analyze` and the relevant tests after every change; don't drop below the current passing count.
- Don't touch the ledger command format or the `pharmacy_private` contract without a migration and a test (`security_and_backend_contract_test.dart`, `ledger_test.dart`).
- Never print, commit, or paste keys, passwords, keystores or `.env` content.
- No commit/push unless asked. No SQL against production — write it, she runs it.

## Open issue: lag after login / big import (2026-12-13)

**Symptom:** after importing PharmaFly (~47k records: ~22.6k products + ~45k sale documents), the app freezes, worst right after logging in again after logout.

**Why:**
1. `lock()` / `_open()` in `admin_flutter/lib/core/session_controller.dart` close the `LocalDatabase` and open a new one on every login, so its plaintext cache is empty. `PharmacyRepository.reload()` then decrypts EVERY record (pure-Dart AES-GCM from package `cryptography`, no native AES on Windows) on the UI isolate: ~70k records + the outbox. That is the multi-second freeze at login.
2. The PharmaFly import leaves ~200 big commands (250 changes each) in the `outbox` table forever (synced rows are kept). `LocalDatabase.queue()` re-decoded all of them whenever any command was added or changed state: every sale and every 30-second sync.
3. `reload()` re-read the whole `document` list (~45k sales) whenever any single document changed (every sale, every sync that pulled a sale).

**Fix (done in code by Claude 2026-12-13; 230 tests pass, new test test/bulk_decrypt_test.dart; needs `build_release.bat` to reach the .exe):**
- `lib/data/local_database.dart`: new `_openMany()` decrypts cache misses in parallel on background isolates (`Isolate.run`, up to 4 workers); `list()` and `queue()` use it. `enqueue()` appends to the cached outbox and `state()` updates the cached row in place instead of throwing the cache away.
- `lib/data/pharmacy_repository.dart` `reload()`: documents are now reloaded incrementally (only changed ids), like products already were.
- Backups of the originals were not committed; `git diff` shows the change.

**If still slow, next steps:** (a) delete synced outbox rows older than a few days (they are never re-sent; check tests that count `db.queue()` first); (b) keep the LocalDatabase open across lock/unlock for the same user so the cache survives; (c) check screens that loop over `repo.documents` on every build (`dashboard_screen.dart:88`, `derived_reports.dart:62,185`) and memoize them by list identity.
Other devices pull the 47k records once on first sync after import (one-time, can take a few minutes).

## Go-live P0 fixes (2026-12-14)

- **Credit sales & customer linking (`pos_provider.dart`, `checkout_screen.dart`, `pharmacy_repository.dart`, `supabase_service.dart`, `pharmafly_importer.dart`, `customers_screen.dart`, `orders_provider.dart`):**
  - Cash sales (`cash`) with empty paid input default to the full net amount and never record as credit (`deferred`); `clearCart()` resets `_paymentMethod` back to `'cash'`. Exact integer piastre getters prevent rounding drift.
  - Added and imported customers (including PharmaFly customers without phone numbers) persist locally (`db.put('customer', ...)`) and link to sales via `party_id` / `customer_name`, so `"آخر فواتير البيع"` displays the real customer name sorted newest-first instead of `"عميل نقدي"`. (Note: `postSale` keeps `apply_core` `op = 'sale'` payload strictly `product` + `document` changes.)
- **"Sell Anyway" (`«بيع على أي حال»`) override (`checkout_screen.dart`, `substitute_dialog.dart`, `pos_provider.dart`):**
  - `choose()` triggers `SubstituteDialog` whenever `availableUnits < requestedUnits` (both zero stock and insufficient non-zero stock), enabling `«بيع على أي حال»` for any non-hard-blocked item (`!status.hardBlocked`). Confirming propagates `stockOverride` and posts/records the sale into the ledger and `"آخر فواتير البيع"`.
- **Clean Arabic error messages (`session_controller.dart`, `pharmacy_repository.dart`, `ledger.dart`, `quick_unlock_panel.dart`, `checkout_screen.dart`):**
  - Expanded `userErrorText` / `syncIssueText` prefix stripping and Arabic exception messages so POS/Checkout and sync status show clean Arabic text without raw `Bad state:` or English exception prefixes.
- **Tablet lag & memory fixes (`local_database.dart`, `session_controller.dart`, `dashboard_screen.dart`, `derived_reports.dart`):**
  - Added `LocalDatabase.pruneSyncedOutbox()` called after `_flushOutbox`; kept `_warmDb` open across `lock()`/`unlock()` for the same user/pharmacy; memoized heavy `repo.documents` loops in `dashboard_screen.dart` and `derived_reports.dart` by list identity/length/dayKey.
- **POS, shortages & settings fixes (`pharmacy_rules.dart`, `shortage_report.dart`, `pharmafly_importer.dart`, `derived_reports.dart`, `app_provider.dart`, `settings_screen.dart`, `checkout_screen.dart`, `pharmacy_shortcuts.dart`, `sale_discount.dart`):**
  - Filtered numeric/symbol-only product names (e.g. `12`, `35`) via `isValidProductName` while keeping alphanumeric names like `1,2,3 EXTRA`.
  - Fixed local persistence of pharmacy name/phone/address in `AppProvider`/`SettingsScreen`; verified `StaffManagementSection` persists directly to Supabase RPCs (`pharmacy_list_members`, `pharmacy_upsert_member`), and fixed `reauthenticate` not to downgrade owner `aal2` MFA.
  - Added `-` partial-unit decrement button (`decrease-qty-$i`), `Shift+F4` invoice discount shortcut via `HardwareKeyboard`, Arabic-Indic digit normalization in discount/received fields, and `Ctrl+S` search focus.
- **Verification (2026-12-14):** `flutter analyze` → `No issues found!`; `flutter test` → `246` passed, `2` skipped (fixture-gated), `0` failed. No new SQL migration is required.

## Pre-launch video audit fixes (2026-12-15)

- **Workbench lag, memoization & numeric-name filtering (`workbench_screen.dart`, `inventory_provider.dart`, `supabase_service.dart`, `inventory_screen.dart`):**
  - Replaced eager 69k-doc `jsonEncode` scan and nested `O(N*M)` / `O(M^2)` loops in `WorkbenchScreen` (Invoices, Shortages, Reports, Archive, and `payment()` invoice dropdown) with memoized `O(M)` indexes, type filter chips, and paginated `ListView.builder` rendering.
  - Memoized `shortageList` and `expiringSoonBatches` in `InventoryProvider`; filtered numeric-only product names (`isValidProductName`) in `SupabaseService.fetchMedicines()` and `InventoryScreen._stockRows()`.
- **Detailed Arabic invoice dialogs & clean labels (`document_labels.dart`, `workbench_screen.dart`, `supabase_service.dart`, `pharmacy_repository.dart`):**
  - Added full Arabic `_showDocumentDetailDialog` for `purchase` (supplier, phone, representative, itemized lines, bonus, unit cost, discount, batch, expiry, paid/remaining), `pharmafly_purchase` (structured header + archive explanation), and `sale` invoices.
  - Added `shortDocumentRef`, `paymentMethodLabel`, `draftTitleLabel`, `importKindLabel`, `mirrorOperationLabel`; removed raw UUIDs and raw English keys across tabs, receipts (`unit_size` in Arabic instead of `u`), and `StateError`s.
- **Counter controls, OCR downscaling, `Ctrl+F`, Expiry search & Arabic guide (`counter_controls.dart`, `session_gate.dart`, `invoice_ocr_service.dart`, `smart_invoice_importer_screen.dart`, `pharmacy_shortcuts.dart`, `main.dart`, `pharmafly_import_screen.dart`, `docs/دليل_شاشات_الصيدلية.md`):**
  - Clarified `"مزامنة الحركات وإخلاء مكان الكاشير على الجهاز ده"` (explicitly not a backup button); added background `Isolate.run` downscaling (`<= 2000px` JPEG) + Egyptian Arabic errors in `InvoiceOcrService`; made `Ctrl+F` context-aware on Inventory/Expiry; added search + status filter chips to `_buildExpiryTab`; added live post-import summary card on `PharmaflyImportScreen`; added `docs/دليل_شاشات_الصيدلية.md`.
- **Verification (2026-12-15):** Added `test/prelaunch_audit_fixes_test.dart`; `flutter analyze` → `No issues found!`; `flutter test` → `250` passed, `2` skipped (fixture-gated), `0` failed. No new SQL migration is required.



## Purchase invoices overhaul (2026-12-18, Claude)

Scope: purchase invoices only (sales untouched).
- **Shared barcodes:** different items may share one barcode. `PharmacyRepository.saveProduct` no longer blocks; manual-entry / workbench show a non-blocking note. `activeBarcodeMatches()` (`catalog_search.dart`) returns every active item for a code (with/without leading zeros); purchase screen + stock intake open `showBarcodeProductPicker` (`widgets/product_picker_dialog.dart`) when >1. `SmartCatalogMatcher` lists all exact hits and marks the row `needsReview`.
- **Line math** (`lib/data/purchase_math.dart`): `public × (1 − base%) × (1 − extra%) × (1 + tax%)` (sequential, never added). Removed hidden pharmacist/distributor margins. Per line: taxable checkbox (default from catalog `tax`, else 0 = exempt), extra discount editable, optional «صافي يدوي» manual line net (wins over computed), «تكلفة العلبة بعد البونص» column. Footer: subtotal / total discount / total tax / net. Saves real `tax_total_minor` + per-line `tax_minor`.
- **Header:** supplier = `RawAutocomplete`; typed text links only to an exact-name supplier, otherwise the old link is cleared at once (new name → new supplier on save). Calendar date picker. Smart importer has an invoice-date field (defaults to detected date), per-row extra % / tax %, and a delete-row button.
- **Cost:** `Product._costEstimate` prefers the weighted cost of purchase batches on hand over stale imported `cost_minor`.
- **Drafts:** `PurchaseInvoiceScreen(initialDraft:)` loads header + lines; receiving a draft posts with `fulfillmentId` + marks the draft received; «حذف المسودة» → `repo.discardDraft`.
- **Edit / cancel posted invoices:** workbench invoice details → «تعديل الفاتورة» (`PurchaseInvoiceScreen(existingInvoice:)`) and «إلغاء / حذف الفاتورة بالكامل» (confirmation). `repo.updatePurchase` / `repo.voidPurchase` send ledger op `purchase_edit`; lines keep their stock batch via `batch_id`. Guards (client + server): no empty invoice; no deleting a line or going below units already sold/returned from its batch; no removing lines when the invoice has supplier returns; total ≥ paid + allocated payments + returns; cancel only when nothing sold/returned/paid. Server (`apply_purchase_edit`) recomputes batches from its own data.
- Tests: `test/purchase_invoice_overhaul_test.dart`, `test/purchase_invoice_screen_widget_test.dart` (UI scenarios = Nadia checklist 1–5), `test/purchase_edit_sql_contract_test.dart`. Verification 2026-12-18: `flutter analyze --no-pub` → No issues found; `flutter test --no-pub` → 277 passed, 2 skipped, 0 failed.

## Hidden-defaults review (2026-12-18, Claude)

- **Purchase base discount:** the fixed 20% default is gone. On picking an item the line fills the base discount of its last posted (non-voided) purchase, same supplier first, then any supplier (`PurchaseMath.lastBaseDiscount`), then the catalog discount if > 0. Never bought → field stays empty, red «مطلوب», and saving is blocked until a value (0 allowed) is typed.
- **Shortage report discount:** app purchases store the net unit price (`discount_minor` ≈ 0), so the report now reads `base_discount_pct` × `extra_discount_pct`; voided purchases are skipped.
- **Expiry alerts:** sold-out batches (quantity ≤ 0) no longer count in «صلاحية قريبة/منتهية».
- Tests: 280 passed, 2 skipped. No SQL migration.
- Open decisions for Nadia (not done): see the thread report (zero-stock never-sold items in النواقص, default reorder level 5 units, customer credit limit, default-margin cost estimate in reports).

## Shortages scope, reorder point, payment methods (2026-12-18, Claude)

Nadia's decisions on the hidden-defaults review: 1 yes, 2 yes, 3 = cash/credit only, 4 keep the estimated cost as is.
- **Shortages scope:** `Product.everMoved` (has batches, or PharmaFly stock-report fields `last_supplier`/`sales_value`, or any app sale/purchase/stock_receipt line via `SalesVelocity.moved`). `ShortageReportRow.moved`; `SmartShortagesView` hides `!moved` rows behind the chip «أصناف عمرها ما اتباعت ولا اتشرت (N)». `DerivedReports.shortages` skips never-moved items unless a manual shortage draft exists. (PharmaFly sale imports are header-only, so only ~1,620 of 22.6k items count as moved.)
- **Reorder point (`Product.minimum`):** manual value wins (`min_stock_manual: true`, or any stored `min_stock_alert` ≠ 5, the old blanket default). Otherwise `autoMinimum` = average weekly sales over the last 28 days (`SalesVelocity.weeklyUnits`, rebuilt in `PharmacyRepository.reload()`), rounded up to whole packs, minimum 1 pack. Inventory edit dialog takes it **in packs**, blank = automatic. `medicineFromProduct` passes the computed minimum.
- **Payment:** checkout offers only نقدي / آجل (SegmentedButton `payment-method`); `PosProvider.setPaymentMethod` coerces anything else to cash. Repository still accepts legacy `card`/`vodafone_cash` so old outbox commands and documents stay valid.
- **Dashboard:** KPI «أصناف محتاجة تتطلب» (moved shortages, with out-of-stock count) replaces «طلبات نواقص مسجّلة».
- Tests: `test/reorder_and_shortage_scope_test.dart`. No SQL migration. Needs `build_release.bat`.

## PharmaFly data audit (2026-12-18, Claude)

- Scanned `D:\projects\pharmacy data` read-only. Already handled by the importer: RTL marks/spaces in barcodes, the «مبيعات غير مكودة» placeholder, negative balances (→ 0), units ≥ pack size, cost > 2× price (estimated), expiry year typos like `2209/12` (→ needs review), shortages + 90-day reports skipped, import order.
- Fixed in `pharmafly_importer.dart`: when the file cost is rejected as a typo, raw `avg_cost`/`cost_value`/`average_profit`/`profit_percent` are no longer stored (they showed 41,008 / 41,346 in the stock report); zero/oversold stock rows drop negative sales/cost values; `discount_pct`/`extra_discount` outside 0–100 are dropped (17 items had e.g. -103266.667). Test in `pharmafly_report_quirks_test.dart`.
- Open question: PharmaFly item column «الضريبة» holds values like 0.05–0.21 on 2,772 items (not a VAT %); the purchase screen reads it as a tax %.
- `sale_payment_test.dart` «sell-anyway … Recent Sales» was stale (review-checkout button sat below the 1280×1000 test viewport after the cash/credit selector was added); it now calls `ensureVisible` first. Full suite 2026-12-18: 287 passed, 2 skipped, 0 failed.

## Laptop / PC / tablet layout (2026-12-18, Claude)

- Target devices: laptop, PC and tablet. `checkout_screen.dart` cart: details scroll, the net total + «مراجعة وإتمام البيع» button are pinned in a footer (`checkout-footer`).
- `smart_shortages_view.dart` picks cards vs table by the width it really gets (`LayoutBuilder`, < 1000 → cards) and uses compact columns so the table fits a landscape tablet/laptop next to the sidebar.
- `purchase_invoice_screen.dart` line table has an always-visible horizontal scrollbar (more columns than a tablet shows).
- New `test/tablet_layout_test.dart`: 6 sizes (800×1280, 1280×800, 1024×600, 600×960, 1366×768, 1920×1080), screenshots in `build/review/tablet/`. Full suite: 293 passed, 2 skipped.
- Android tablet: `android/key.properties` + keystore exist on this laptop; build with `flutter build apk --release --dart-define-from-file=..\.env` (build_release.bat only builds Windows).

## Full audit + Arabic guide (2026-12-18, Claude)

- **POS shared barcode:** `InventoryProvider.exactCodeMatches()` returns every active item for a barcode; `checkout_screen.dart` `chooseResult()` opens `showBarcodeProductPicker` when >1 instead of silently picking one. Camera scan now adds the item right away (calls `chooseResult()`). Test: `test/pos_shared_barcode_test.dart`.
- **Cash drawer after walk-in returns:** `PharmacyRepository.cashNet` subtracts `customer_return` documents with no `party_id` (walk-in customers are refunded in cash; server refuses a `customer_refund` without a party). Account-customer returns still only lower the balance. Test: `test/audit_1218_fixes_test.dart`.
- **Arabic digits / bad numbers:** workbench `form()` converts numeric answers typed in Arabic digits; stock intake accepts them; `userErrorText(FormatException)` shows an Arabic message instead of "Invalid radix-10 number".
- **Reuse a cancelled invoice number (Nadia approved):** `receivePurchase` and smart import skip `voided` purchases in the same-supplier/same-reference check; server side is migration `20261218000000_reuse_cancelled_purchase_number.sql` (patches both checks inside `apply_core` via `pg_get_functiondef` + replace, idempotent, raises if the text does not match). Tested on local Postgres 18 against the real validator text (twice, CRLF source). **NOT applied yet** — run after 20261217000000.
- Guide for the owner: `دليل_البرنامج.md` (repo root).
