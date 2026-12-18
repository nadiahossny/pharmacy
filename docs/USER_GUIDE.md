# Step-by-Step User Guide (طريقة استخدام النظام خطوة بخطوة)

This guide explains how to use the Flutter Admin & Counter App day-to-day. You can also access the interactive in-app guide anytime via **Guide (دليل التشغيل)** in the navigation bar.

---

## 1. Selling Medicine at the Counter (البيع على الكاشير)

1. **Open Checkout**: Click **New Sale (بيع جديد)** on the Dashboard or open **Checkout (الكاشير)**.
2. **Add Items**:
   - Scan the barcode or type the medicine name / active ingredient in the search box.
   - Check the **pack/unit size**, **quantity**, and **expiry date** before adding.
   - To edit quantity on a cart line, click the quantity or use keyboard navigation.
3. **Discounts (الخصومات)**:
   - Press **`F4`** to apply an **Item Discount (خصم صنف)** (amount in EGP or `%`).
   - Press **`Shift + F4`** to apply an **Invoice Discount (خصم فاتورة)** across the subtotal.
4. **Credit / Deferred Customer (البيع الآجل / على الحساب)**:
   - Click **Customer Account (حساب العميل)**.
   - Choose an **Existing account (عميل مسجل)** from the dropdown or enter the customer's **Name (الاسم)** and **Phone — account ID (الهاتف — كود الحساب)**, then click **Save (حفظ)**.
   - *Note*: Partial or deferred payment (`Paid < Net Total`) requires a named customer account.
5. **Review & Complete Sale (`Ctrl + Enter`)**:
   - Click **Review Checkout (مراجعة وإتمام البيع)** or press **`Ctrl + Enter`**.
   - Verify the lines, net total, and paid amount, then click **Confirm sale and print (تأكيد البيع والطباعة)** **once**.
   - **If the printer jams or fails**: Do **not** ring up the sale again. Go to **Workbench (الفواتير والإدارة) → Invoices (الفواتير)**, find the recorded invoice, and click **Reprint (إعادة طباعة)**.

---

## 2. Adding Products & Receiving Purchases (إضافة الأصناف واستلام المشتريات)

The system separates **Catalog Entry**, **Purchase Drafts**, and **Physical Receipt**:

1. **Add a Missing Product (Owner)**:
   - Go to **Workbench → Invoices → Add Product (إضافة صنف)**.
   - Enter name, barcode, base units per pack (`pack_units`), and price. *(This adds the catalog card without stock).*
2. **Create a Purchase Draft (Owner)**:
   - Go to **Workbench → Drafts / Purchases (مسودات ومشتريات)** → **Purchase invoice / order (فاتورة / طلب شراء)**.
   - Select the supplier, enter the invoice reference, and add lines (specify whether the quantity is in packs or base units, plus any bonus units).
   - Click **Review and save draft (مراجعة وحفظ مسودة)**. *Stock does not change yet.*
3. **Physical Receipt at the Counter (استلام فعلي على الكاشير)**:
   - When the boxes physically arrive at the pharmacy counter, open **Drafts / Purchases** and click the **Receive (استلام / Box icon)** button next to the draft.
   - Verify that every line has its actual **unit cost**, **batch number (التشغيلة)**, and **expiry date (`YYYY-MM-DD`)**.
   - Re-enter the **Invoice Reference (رقم الفاتورة)** to confirm physical receipt. Stock and the supplier's balance update immediately.

---

## 3. Shortages (مراجعة النواقص)

1. Go to **Workbench → Shortages (النواقص)** (or the Shortages tab).
2. Review usable stock, minimum reorder thresholds, and suggested order quantities.
3. Click any item with a suggested quantity (Owner) to pre-fill a **Purchase Draft**, then save it for ordering.

---

## 4. Returns (المرتجعات)

1. Go to **Workbench → Invoices (الفواتير)** and locate the **original sale or purchase invoice**.
2. Select **Linked Return (مرتجع مرتبط)**, enter the returned quantity and condition/reason.
3. **Remote Return Requests**: If the Owner initiates a return remotely from Android, it saves as a draft requiring physical confirmation at the counter PC once the medicine is inspected.
4. **Cash Refund**: If cash is paid back to the customer, record a **Customer Refund (رد نقدية لعميل)** under **Cash & Accounts** and allocate it to the return invoice.

---

## 5. Cash, Payments & Expenses (النقدية والحسابات)

1. In **Workbench**, click **Cash and accounts (نقدية وحسابات)**.
2. Choose the movement type:
   - **Supplier payment (سداد مورد)**
   - **Customer payment (تحصيل عميل)**
   - **Customer refund (رد نقدية لعميل)**
   - **Supplier refund (استرداد من المورد)**
   - **Expense (مصروف)** *(uses `Pharmacy cash — expense only`)*
3. Select the party, enter the amount in EGP, add the reason, and optionally link it to a specific invoice.

---

## 6. Offline Work, Sync & End-of-Day Closing (العمل بدون إنترنت وتقفيل اليوم)

1. **Working Offline**:
   - If the internet drops, the counter can continue selling offline for up to **24 hours** using the local PIN.
   - When internet returns, go to **Workbench → Sync (المزامنة)** and click **Sync**. Never delete pending items or re-enter sales.
2. **Trial Mirroring (أثناء فترة التجربة)**:
   - While testing alongside Pharmafly, open **Workbench → Sync** and link each operation's Pharmafly receipt number so you can export and compare the trial ledger.
3. **End-of-Day Closing (تقفيل اليوم)**:
   - Go to **Workbench → Reports (التقارير)** → **Cash Count (جرد الكاش)**, count physical cash in the drawer, review any difference, and save the reconciliation.
   - Check **Sync** to ensure no operations are stuck waiting for review.
   - Go to **Backups (النسخ الاحتياطي)** and save an encrypted backup copy to your external drive.
