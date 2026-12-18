enum WorkbenchSection {
  invoices,
  purchases,
  shortages,
  suppliers,
  imports,
  reports,
  sync,
  backups,
}

class GuideText {
  final String ar, en;
  const GuideText(this.ar, this.en);
  String inLanguage(bool arabic) => arabic ? ar : en;
}

enum GuideEffect { open, draft, record, sync, file, restore }

class GuideDestination {
  final int page;
  final WorkbenchSection section;
  const GuideDestination(this.page, [this.section = WorkbenchSection.invoices]);
}

class GuideButton {
  final String id;
  final GuideText label, location, action, result, difference;
  final GuideEffect effect;
  final GuideDestination destination;
  final bool ownerOnly, counterOnly;
  const GuideButton(
    this.id,
    this.label,
    this.location,
    this.action,
    this.result,
    this.difference,
    this.effect,
    this.destination, {
    this.ownerOnly = false,
    this.counterOnly = false,
  });
}

class GuideStep {
  final String buttonId;
  final GuideText instruction;
  const GuideStep(this.buttonId, this.instruction);
}

class GuideTask {
  final String id;
  final GuideText title;
  final List<GuideStep> steps;
  const GuideTask(this.id, this.title, this.steps);
}

// These destinations open a screen only. The guide never submits transactions.
const guideButtons = <GuideButton>[
  GuideButton(
    'new-sale',
    GuideText('بيع جديد', 'New sale'),
    GuideText('لوحة التحكم', 'Dashboard'),
    GuideText(
      'بيفتح شاشة الكاشير. دوّر على الصنف وراجع العبوة والكمية.',
      'Opens checkout. Find the product and check the pack and quantity.',
    ),
    GuideText('لسه مفيش بيع اتسجّل.', 'No sale has been recorded yet.'),
    GuideText(
      'فتح الكاشير غير إتمام البيع؛ التسجيل بيحصل في آخر خطوة.',
      'Opening checkout is different from completing a sale; recording happens at the final step.',
    ),
    GuideEffect.open,
    GuideDestination(2),
  ),
  GuideButton(
    'customer',
    GuideText(
      'اختيار عميل للآجل',
      'اختيار عميل للآجل',
    ),
    GuideText('الكاشير ← الفاتورة', 'Checkout → Invoice'),
    GuideText(
      'اختار عميل مسجّل أو اكتب بياناته قبل البيع على الحساب.',
      'Choose an existing customer or enter their details before a credit sale.',
    ),
    GuideText(
      'العميل بيتربط بالفاتورة اللي بتجهّزها.',
      'The customer is attached to the invoice you are preparing.',
    ),
    GuideText(
      'اختيار العميل مش تحصيل فلوس ولا تسجيل البيع.',
      'Choosing a customer does not collect money or record the sale.',
    ),
    GuideEffect.draft,
    GuideDestination(2),
  ),
  GuideButton(
    'checkout',
    GuideText(
      'مراجعة وإتمام البيع · Ctrl+Enter',
      'Review checkout · Ctrl+Enter',
    ),
    GuideText('الكاشير ← آخر الفاتورة', 'Checkout → Invoice footer'),
    GuideText(
      'افتح المراجعة، وراجع الأصناف والكميات والخصم والدفع. التسجيل بيحصل لما تضغط «تأكيد البيع والطباعة» في المراجعة.',
      'Open review and check products, quantities, discounts and payment. Posting happens only when you confirm in the review dialog.',
    ),
    GuideText(
      'فتح المراجعة لوحده مش بيسجّل بيع. بعد التأكيد، المخزون والحساب بيتحدّثوا قبل الطباعة.',
      'Opening review does not post a sale. Confirmation updates stock and accounts before printing.',
    ),
    GuideText(
      'لو الطباعة فشلت، راجع الفاتورة وأعد طباعتها؛ متسجّلش نفس البيع تاني.',
      'If printing fails, find the invoice and reprint it; do not record the sale again.',
    ),
    GuideEffect.record,
    GuideDestination(2),
    counterOnly: true,
  ),
  GuideButton(
    'clear',
    GuideText('فضّي الفاتورة', 'فضّي الفاتورة'),
    GuideText('الكاشير ← أعلى الفاتورة', 'Checkout → Invoice header'),
    GuideText(
      'بيشيل الأصناف من الفاتورة اللي لسه بتجهّزها.',
      'Removes items from the invoice currently being prepared.',
    ),
    GuideText(
      'السلة بتفضى قبل إتمام البيع.',
      'The unposted cart becomes empty.',
    ),
    GuideText(
      'مش بيلغي فاتورة اتسجّلت. الفاتورة المسجّلة ليها مرتجع مرتبط.',
      'Does not cancel a recorded invoice. Use a linked return for a recorded sale.',
    ),
    GuideEffect.draft,
    GuideDestination(2),
  ),
  GuideButton(
    'product',
    GuideText('إضافة صنف', 'Add product'),
    GuideText('الفواتير والإدارة ← الفواتير', 'Workbench → Invoices'),
    GuideText(
      'سجّل الاسم والباركود ووحدات العبوة والسعر.',
      'Enter the name, barcode, pack units and price.',
    ),
    GuideText(
      'بيضيف بيانات الصنف من غير مخزون افتتاحي.',
      'Adds the product catalog entry without opening stock.',
    ),
    GuideText(
      'إضافة صنف غير استلام بضاعة؛ الكمية بتتسجّل في حركة مخزون منفصلة.',
      'Adding a product differs from receiving goods; quantities require a separate stock operation.',
    ),
    GuideEffect.record,
    GuideDestination(1),
    ownerOnly: true,
  ),
  GuideButton(
    'purchase',
    GuideText('فاتورة / طلب شراء', 'Purchase invoice / order'),
    GuideText(
      'الفواتير والإدارة ← مسودات ومشتريات',
      'Workbench → Drafts / purchases',
    ),
    GuideText(
      'اختار المورد واكتب رقم الفاتورة، وبعدها ضيف الأصناف والتكلفة.',
      'Choose the supplier, enter the invoice reference, then add products and costs.',
    ),
    GuideText(
      'بتجهّز فاتورة شراء للمراجعة.',
      'Prepares a purchase for review.',
    ),
    GuideText(
      'تجهيز فاتورة الشراء مش معناه إن البضاعة اتسلّمت.',
      'Preparing a purchase invoice does not receive the goods.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
  ),
  GuideButton(
    'save-draft',
    GuideText('مراجعة وحفظ مسودة', 'Review and save draft'),
    GuideText(
      'داخل فاتورة الشراء ← بعد إضافة البنود',
      'Purchase dialog → After adding lines',
    ),
    GuideText(
      'راجع الكميات والتكلفة والخصم والمدفوع، واحفظ الشغل لحد الاستلام.',
      'Review quantities, costs, discount and payment; save the work until receipt.',
    ),
    GuideText(
      'المسودة بتتحفظ. المخزون مش بيتغيّر.',
      'Saves the draft. Stock does not change.',
    ),
    GuideText(
      'الحفظ للمراجعة؛ «استلام» هو اللي بيسجّل البضاعة فعليًا.',
      'Save keeps work for review; Receive records the actual goods.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
  ),
  GuideButton(
    'confirm-order',
    GuideText('تأكيد الطلب الوارد', 'Confirm incoming order'),
    GuideText(
      'مسودات ومشتريات ← علامة الصح جنب مسودة الشراء',
      'Drafts / purchases → Check icon beside the purchase draft',
    ),
    GuideText(
      'بيغيّر علامة تأكيد الطلب على المسودة. الضغط تاني بيشيل العلامة.',
      'Toggles the draft’s confirmed flag. Selecting again clears the flag.',
    ),
    GuideText('حالة المسودة بتتغيّر بس.', 'Only the draft status changes.'),
    GuideText(
      'علامة التأكيد غير «استلام»؛ مش بتزوّد المخزون.',
      'The confirmation flag differs from Receive; it does not add stock.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
  ),
  GuideButton(
    'receive',
    GuideText('استلام', 'Receive'),
    GuideText(
      'مسودات ومشتريات ← علامة الصندوق جنب المسودة',
      'Drafts / purchases → Box icon beside the draft',
    ),
    GuideText(
      'طابق البضاعة بالفاتورة، وكمّل التكلفة والتشغيلة والصلاحية، واكتب رقم الفاتورة للتأكيد.',
      'Match goods to the invoice, complete costs, batches and expiry dates, then confirm the invoice reference.',
    ),
    GuideText(
      'المخزون وحساب المورد بيتحدّثوا من الفاتورة الفعلية.',
      'Updates stock and the supplier account from the actual receipt.',
    ),
    GuideText(
      'ده استلام فعلي، عكس حفظ المسودة أو علامة تأكيد الطلب.',
      'This is physical receipt, unlike saving a draft or marking an order confirmed.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
    counterOnly: true,
  ),
  GuideButton(
    'shortages',
    GuideText('إعدادات الطلب', 'Reorder settings'),
    GuideText(
      'النواقص ← علامة القلم جنب الصنف',
      'Shortages → Pencil icon beside the product',
    ),
    GuideText(
      'راجع حد الطلب والمخزون المستهدف وعدد أيام التوريد.',
      'Review the minimum, target stock and lead time.',
    ),
    GuideText(
      'بيغيّر أساس الكمية المقترحة للطلب.',
      'Changes how suggested order quantities are calculated.',
    ),
    GuideText(
      'التعديل مش بيطلب بضاعة. اضغط على الصنف لتجهيز مسودة شراء لو الكمية المقترحة أكبر من صفر.',
      'Editing does not place an order. Select a product with a positive suggestion to prepare a purchase draft.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.shortages),
    ownerOnly: true,
  ),
  GuideButton(
    'return',
    GuideText('مرتجع مرتبط', 'Linked return'),
    GuideText(
      'الفواتير ← قائمة الفاتورة الأصلية',
      'Invoices → Original invoice menu',
    ),
    GuideText(
      'اختار البند والكمية والسبب، وحدّد هل الدوا صالح للبيع ولا محتاج عزل.',
      'Choose the line, quantity and reason; decide whether the goods are saleable or quarantined.',
    ),
    GuideText(
      'على الكاشير: بيسجّل مرتجع. عن بُعد: بيحفظ طلب لحد التأكيد الفعلي.',
      'At the counter: records a return. Remotely: saves a request pending physical confirmation.',
    ),
    GuideText(
      'المرتجع غير رد الفلوس؛ سجّل رد النقدية كحركة منفصلة حسب الصلاحية.',
      'A return differs from refunding money; record the cash refund separately with the required permission.',
    ),
    GuideEffect.record,
    GuideDestination(1),
  ),
  GuideButton(
    'physical',
    GuideText('تأكيد فعلي', 'Physical confirmation'),
    GuideText(
      'مسودات ومشتريات ← علامة المراجعة جنب طلب المرتجع أو الجرد',
      'Drafts / purchases → Review icon beside a return or count request',
    ),
    GuideText(
      'راجع البضاعة أو العدّ الفعلي قبل التأكيد.',
      'Check the physical goods or stock count before confirming.',
    ),
    GuideText(
      'طلب المرتجع أو الجرد بيتحوّل لحركة مؤكدة.',
      'Turns the return or stock-count request into a recorded operation.',
    ),
    GuideText(
      'ده مش علامة تأكيد طلب الشراء؛ هنا المخزون بيتغيّر فعليًا.',
      'Unlike the purchase confirmation flag, this actually changes stock.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
    counterOnly: true,
  ),
  GuideButton(
    'payment',
    GuideText('نقدية / سداد', 'Cash / payment'),
    GuideText('الفواتير والإدارة ← الفواتير', 'Workbench → Invoices'),
    GuideText(
      'اختار نوع الحركة والعميل أو المورد، واكتب المبلغ والسبب واربط الفاتورة لو موجودة.',
      'Choose the movement and party, enter amount and reason, and allocate to an invoice if applicable.',
    ),
    GuideText(
      'بيسجّل حركة فلوس وحساب؛ مش حركة دواء.',
      'Records cash and account movement, not a medicine movement.',
    ),
    GuideText(
      'الموظف يقدر يحصّل من عميل. المورد والمصروف ورد الفلوس محتاجين المالك.',
      'Staff can collect customer payments. Supplier payments, expenses and refunds require the owner.',
    ),
    GuideEffect.record,
    GuideDestination(1),
    counterOnly: true,
  ),
  GuideButton(
    'reprint',
    GuideText('إعادة طباعة', 'Reprint'),
    GuideText('الفواتير ← قائمة الفاتورة', 'Invoices → Invoice menu'),
    GuideText(
      'اختار الفاتورة المحفوظة واطبع البون تاني.',
      'Choose the saved invoice and print its receipt again.',
    ),
    GuideText(
      'بيطبع نفس الفاتورة من غير بيع جديد.',
      'Prints the same invoice without another sale.',
    ),
    GuideText(
      'استخدمه لو البون مطلعش؛ متضغطش إتمام البيع تاني لنفس العملية.',
      'Use this if the receipt did not print; do not complete the same sale again.',
    ),
    GuideEffect.file,
    GuideDestination(1),
  ),
  GuideButton(
    'import',
    GuideText('استيراد Excel / CSV', 'Import Excel / CSV'),
    GuideText(
      'الفواتير والإدارة ← استيراد وأرشيف',
      'Workbench → Imports / archive',
    ),
    GuideText(
      'اختار الملف ونوع البيانات، واربط الأعمدة وراجع الصفوف.',
      'Choose the file and data type, map columns and review rows.',
    ),
    GuideText(
      'بيجهّز معاينة قبل تأكيد الاستيراد.',
      'Prepares a preview before committing the import.',
    ),
    GuideText(
      'فتح الملف مش تأكيد. الأرشيف القديم للمراجعة، مش لتغيير المخزون أو الحسابات.',
      'Opening a file does not commit it. Historical archives do not change stock or accounts.',
    ),
    GuideEffect.open,
    GuideDestination(1, WorkbenchSection.imports),
    ownerOnly: true,
  ),
  GuideButton(
    'import-later',
    GuideText('احفظ وكمّل بعدين', 'Save for later'),
    GuideText('داخل مراجعة الاستيراد', 'Import review dialog'),
    GuideText(
      'احفظ قرارات المراجعة، وافتح نفس الملف لما تحب تكمّل.',
      'Save review decisions and reopen the same file to continue later.',
    ),
    GuideText(
      'المراجعة بتتحفظ من غير اعتماد الاستيراد.',
      'Keeps the review without committing the import.',
    ),
    GuideText(
      'غير «تأكيد الاستيراد» اللي بيطبّق البيانات حسب نوع الاستيراد.',
      'Unlike Confirm import, which applies data according to the selected import type.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.imports),
    ownerOnly: true,
  ),
  GuideButton(
    'import-confirm',
    GuideText('تأكيد الاستيراد', 'Confirm import'),
    GuideText('داخل مراجعة الاستيراد', 'Import review dialog'),
    GuideText(
      'راجع الأخطاء والتطابقات الأول، وبعدها أكّد الملف.',
      'Resolve errors and product matches before confirming.',
    ),
    GuideText(
      'بيطبّق نوع البيانات اللي اخترته. التشغيلات من غير صلاحية بتفضل معزولة من البيع.',
      'Applies the chosen data type. Batches without expiry remain blocked from sale.',
    ),
    GuideText(
      'ممكن يغيّر الأرصدة حسب النوع؛ مش مجرد حفظ المراجعة.',
      'May change balances depending on import type; it is not just saving the review.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.imports),
    ownerOnly: true,
  ),
  GuideButton(
    'sync',
    GuideText('مزامنة', 'Synchronize'),
    GuideText(
      'الفواتير والإدارة ← التجربة والمزامنة',
      'Workbench → Trial / sync',
    ),
    GuideText(
      'وصّل الإنترنت واضغط مزامنة، وراجع أي حركة محتاجة مراجعة.',
      'Connect to the internet, synchronize and inspect any transaction needing attention.',
    ),
    GuideText(
      'بيرفع الحركات المحفوظة وبيحدّث البيانات من السحابة.',
      'Uploads saved operations and downloads cloud changes.',
    ),
    GuideText(
      'المزامنة مش نسخة احتياطية. متكرّرش بيع محفوظ لمجرد إنه مستني المزامنة.',
      'Sync is not a backup. Do not repeat a saved sale because it is pending sync.',
    ),
    GuideEffect.sync,
    GuideDestination(1, WorkbenchSection.sync),
  ),
  GuideButton(
    'mirror',
    GuideText('تسجيل مرجع فارمافلاي', 'Record Pharmafly reference'),
    GuideText(
      'التجربة والمزامنة ← علامة الربط جنب الحركة',
      'Trial / sync → Link icon beside the operation',
    ),
    GuideText(
      'أثناء التجربة سجّل الحركة في فارمافلاي بإيدك، وبعدها اكتب رقمها هنا.',
      'During the trial, manually enter the operation in Pharmafly, then record its reference here.',
    ),
    GuideText(
      'بيحفظ رابط المراجعة بين الحركة ورقمها في فارمافلاي.',
      'Keeps the reconciliation reference between this operation and Pharmafly.',
    ),
    GuideText(
      'الزر مش بينقل الحركة لفارمافلاي تلقائيًا.',
      'This button does not automatically send the operation to Pharmafly.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.sync),
  ),
  GuideButton(
    'cash-count',
    GuideText('مطابقة نقدية اليوم', 'Reconcile today’s cash'),
    GuideText('الفواتير والإدارة ← تقارير', 'Workbench → Reports'),
    GuideText(
      'اكتب رصيد بداية اليوم والكاش اللي عدّيته فعليًا، وسجّل ملاحظات الفرق.',
      'Enter opening cash and the physical closing count; note any difference.',
    ),
    GuideText(
      'بيحفظ نتيجة مطابقة النقدية.',
      'Saves the cash reconciliation result.',
    ),
    GuideText(
      'غير «نقدية / سداد»؛ المطابقة مش تحصيل ولا دفع فاتورة.',
      'Unlike Cash / payment, reconciliation is not collecting or paying an invoice.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.reports),
    ownerOnly: true,
    counterOnly: true,
  ),
  GuideButton(
    'export',
    GuideText('تصدير دفتر التجربة', 'Export trial ledger'),
    GuideText(
      'الفواتير والإدارة ← التجربة والمزامنة',
      'Workbench → Trial / sync',
    ),
    GuideText(
      'اختار مكان تحفظ فيه ملف CSV للمراجعة والمطابقة.',
      'Choose where to save a CSV file for review and reconciliation.',
    ),
    GuideText(
      'بيطلع تقرير بالحركات والمراجع.',
      'Creates a report of transactions and references.',
    ),
    GuideText(
      'ملف التقرير مش نسخة استعادة كاملة ومش بيعمل مزامنة.',
      'The report is not a full restore backup and does not synchronize.',
    ),
    GuideEffect.file,
    GuideDestination(1, WorkbenchSection.sync),
  ),
  GuideButton(
    'backup',
    GuideText('تصدير نسخة مشفرة', 'Export encrypted backup'),
    GuideText('الفواتير والإدارة ← النسخ الاحتياطي', 'Workbench → Backups'),
    GuideText(
      'اختار كلمة مرور ١٢ حرف أو أكتر، واحفظ الملف وكلمة المرور برّه الكمبيوتر.',
      'Choose a password of at least 12 characters; keep the file and recovery password off this computer.',
    ),
    GuideText(
      'بيحفظ نسخة مشفرة من البيانات والمرفقات اللي على الجهاز.',
      'Saves an encrypted copy of local data and attachments.',
    ),
    GuideText(
      'غير المزامنة وتقرير CSV. بيانات السحابة ليها نسخ احتياطي منفصل.',
      'Unlike sync or a CSV report. Cloud data needs a separate backup.',
    ),
    GuideEffect.file,
    GuideDestination(1, WorkbenchSection.backups),
    ownerOnly: true,
  ),
  GuideButton(
    'daily-backup',
    GuideText('نسخ يومي', 'Daily backup'),
    GuideText('الفواتير والإدارة ← النسخ الاحتياطي', 'Workbench → Backups'),
    GuideText(
      'اختار مجلد النسخ وكلمة المرور. وصّل قرص النسخ وخلي تطبيق المالك مفتوح على الكاشير.',
      'Choose a backup folder and password. Keep the backup drive connected and the owner app open at the counter.',
    ),
    GuideText(
      'بيجهّز نسخ يومي أثناء فتح التطبيق؛ مش خدمة شغالة والبرنامج مقفول.',
      'Configures daily backups while the app is open; it does not run when the app is closed.',
    ),
    GuideText(
      '«تصدير نسخة مشفرة» نسخة بإيدك دلوقتي؛ «نسخ يومي» إعداد متكرر أثناء تشغيل التطبيق.',
      'Export encrypted backup saves one copy now; Daily backup configures recurring copies while the app runs.',
    ),
    GuideEffect.file,
    GuideDestination(1, WorkbenchSection.backups),
    ownerOnly: true,
    counterOnly: true,
  ),
  GuideButton(
    'restore',
    GuideText('استعادة لقاعدة فارغة', 'Restore empty database'),
    GuideText('الفواتير والإدارة ← النسخ الاحتياطي', 'Workbench → Backups'),
    GuideText(
      'للتعافي: استخدم قاعدة فاضية، واختار ملف النسخة واكتب كلمة مرورها.',
      'For recovery: use an empty database, choose the backup file and enter its password.',
    ),
    GuideText(
      'بيرجّع البيانات من النسخة إلى قاعدة التعافي الفاضية.',
      'Restores backup data into an empty recovery database.',
    ),
    GuideText(
      'الاستعادة بتدخل بيانات؛ التصدير بيطلع ملف. مش خطوة بتعملها كل يوم على قاعدة الشغل.',
      'Restore imports data; export creates a file. Do not restore into the working database as a daily task.',
    ),
    GuideEffect.restore,
    GuideDestination(1, WorkbenchSection.backups),
    ownerOnly: true,
  ),
];

const extraGuideButtons = <GuideButton>[
  GuideButton(
    'supplier',
    GuideText('مورد جديد', 'New supplier'),
    GuideText('الفواتير والإدارة ← الموردون', 'Workbench → Suppliers'),
    GuideText(
      'اكتب اسم المورد ورقم الموبايل واسم المندوب.',
      'Enter the supplier name, phone and representative.',
    ),
    GuideText(
      'بيسجّل بيانات مورد تقدر تختاره في الشراء.',
      'Adds a supplier you can select when purchasing.',
    ),
    GuideText(
      'إضافة المورد مش فاتورة شراء ولا سداد.',
      'Adding a supplier is not a purchase or a payment.',
    ),
    GuideEffect.record,
    GuideDestination(1, WorkbenchSection.suppliers),
    ownerOnly: true,
  ),
  GuideButton(
    'purchase-line',
    GuideText('إضافة بند', 'Add line'),
    GuideText(
      'داخل فاتورة الشراء ← مراجعة البنود',
      'Purchase dialog → Line review',
    ),
    GuideText(
      'بيفتح بيانات صنف تاني تضيفه لنفس مسودة الشراء.',
      'Opens another product line to add to the same purchase draft.',
    ),
    GuideText(
      'بتكمّل بنود الفاتورة قبل حفظ المسودة.',
      'Continues preparing invoice lines before saving the draft.',
    ),
    GuideText(
      '«إضافة بند» يكمّل الإدخال؛ «مراجعة وحفظ مسودة» يحفظه؛ «استلام» يحدّث المخزون.',
      'Add line continues entry; Review and save draft saves it; Receive updates stock.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
  ),
  GuideButton(
    'photo',
    GuideText('صورة دواء أو فاتورة', 'Medicine / invoice photo'),
    GuideText(
      'الفواتير والإدارة ← مسودات ومشتريات',
      'Workbench → Drafts / purchases',
    ),
    GuideText(
      'اختار نوع الصورة والتقطها أو افتحها، وراجع أي نص البرنامج قدر يقراه.',
      'Choose the image type, capture or open it, then review any recognized text.',
    ),
    GuideText(
      'بيحفظ صورة ومسودة محتاجة مراجعة.',
      'Saves the image and a draft requiring review.',
    ),
    GuideText(
      'الصورة وقراءة النص مش استلام بضاعة ولا تسعير معتمد.',
      'A photo or recognized text is not a receipt of goods or approved pricing.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.purchases),
  ),
  GuideButton(
    'convert-photo',
    GuideText(
      'تحويل لمسودة بعد مراجعة القيم',
      'Convert after reviewing all fields',
    ),
    GuideText(
      'مسودات ومشتريات ← علامة التحرير جنب الصورة',
      'Drafts / purchases → Edit icon beside the image',
    ),
    GuideText(
      'راجع النص والباركود. حوّل صورة الدواء لبيانات صنف أو الفاتورة لمسودة شراء.',
      'Review the text and barcode. Convert a medicine image to product details or an invoice image to a purchase draft.',
    ),
    GuideText(
      'بيجهّز بيانات قابلة للمراجعة والحفظ حسب نوع الصورة.',
      'Prepares editable details for review and saving according to image type.',
    ),
    GuideText(
      'راجع كل قيمة بنفسك؛ التحويل مش تأكيد استلام.',
      'Check every value yourself; conversion is not confirmation of receipt.',
    ),
    GuideEffect.draft,
    GuideDestination(1, WorkbenchSection.purchases),
    ownerOnly: true,
  ),
  GuideButton(
    'verify-expiry',
    GuideText('تحقق من صلاحية مستوردة', 'Verify imported expiry'),
    GuideText('الفواتير والإدارة ← الفواتير', 'Workbench → Invoices'),
    GuideText(
      'اختار التشغيلة اللي من غير صلاحية، واقرا التاريخ من العبوة الفعلية وسجّل سبب التحقق.',
      'Choose a batch missing expiry, read the actual packaging and record the verification reason.',
    ),
    GuideText(
      'بيحدّث الصلاحية بعد التحقق. المتاح للبيع بيتحدد حسب التاريخ.',
      'Updates verified expiry. Availability for sale depends on that date.',
    ),
    GuideText(
      'ده تحقق من بضاعة موجودة؛ مش استلام كمية جديدة. متخمّنش التاريخ.',
      'Verifies existing goods; does not receive a new quantity. Never guess the date.',
    ),
    GuideEffect.record,
    GuideDestination(1),
    ownerOnly: true,
    counterOnly: true,
  ),
  GuideButton(
    'stock-count',
    GuideText('جرد / تسوية', 'Count / adjustment'),
    GuideText('الفواتير والإدارة ← الفواتير', 'Workbench → Invoices'),
    GuideText(
      'عدّ وحدات التشغيلة فعليًا، واكتب العدد والسبب.',
      'Physically count batch units and enter the count and reason.',
    ),
    GuideText(
      'على الكاشير بيعدّل الرصيد. عن بُعد بيحفظ طلب جرد للمراجعة.',
      'At the counter, adjusts stock. Remotely, saves a count request for review.',
    ),
    GuideText(
      'الجرد بيصحّح كمية موجودة؛ مش بيع ولا استلام فاتورة جديدة.',
      'A stock count corrects an existing quantity; it is not a sale or new purchase receipt.',
    ),
    GuideEffect.record,
    GuideDestination(1),
    ownerOnly: true,
  ),
];

const dailyGuideButtons = <GuideButton>[
  GuideButton(
    'simple-intake',
    GuideText('إضافة بضاعة', 'Receive stock'),
    GuideText('القائمة الرئيسية ← إضافة بضاعة', 'Main menu → Receive stock'),
    GuideText(
      'اختار الصنف، واكتب الكمية والوحدة وتاريخ الصلاحية اللي على العلبة. رقم التشغيلة والتكلفة اختياريين.',
      'Choose the product, quantity, unit and expiry printed on the pack. Batch number and cost are optional.',
    ),
    GuideText(
      'التأكيد بيزوّد المخزون بالكمية دي مرة واحدة.',
      'Confirmation adds this quantity to stock once.',
    ),
    GuideText(
      'إضافة صنف بتسجّل اسمه وسعره بس. إضافة بضاعة هي اللي بتزوّد الكمية؛ مش بتسجّل مديونية مورد.',
      'Add product saves its name and price. Receive stock adds quantity without supplier debt.',
    ),
    GuideEffect.record,
    GuideDestination(6),
    counterOnly: true,
  ),
  GuideButton(
    'daily-shortages',
    GuideText('النواقص', 'Shortages'),
    GuideText('القائمة الرئيسية ← النواقص', 'Main menu → Shortages'),
    GuideText(
      'اكتب جزء من الاسم أو اختار المورد. عدّل المطلوب بالعلبة أو ضيف ناقص يدوي، وحدد اللي عايز تطبعه.',
      'Search part of the name or filter by supplier. Edit requested packs, add a manual shortage and select rows to print.',
    ),
    GuideText(
      'بتعرف اللي محتاج يتطلب، من غير تغيير المخزون.',
      'Shows what needs ordering without changing stock.',
    ),
    GuideText(
      'نواقص فارمافلاي وتعديلاتها معاينة محلية بس. الطلب اليدوي الجديد بيتزامن، من غير إضافة مخزون أو طلب شراء تلقائي.',
      'Pharmafly shortage previews and edits remain local. New manual requests synchronize without changing stock or placing orders.',
    ),
    GuideEffect.open,
    GuideDestination(7),
  ),
  GuideButton(
    'daily-expiry',
    GuideText('الصلاحية', 'Expiry'),
    GuideText('القائمة الرئيسية ← الصلاحية', 'Main menu → Expiry'),
    GuideText(
      'راجع التشغيلات المنتهية واللي قربت تنتهي. طابق التنبيه بتاريخ العلبة على الرف.',
      'Review expired and expiring batches. Match each alert with the pack on the shelf.',
    ),
    GuideText(
      'بيظهر تنبيه؛ فتح القائمة لوحده مش بيشيل البضاعة من المخزون.',
      'Shows alerts; opening the list does not remove stock.',
    ),
    GuideText(
      'النواقص بتراجع الكمية، والصلاحية بتراجع تاريخ كل تشغيلة.',
      'Shortages checks quantity; expiry checks each batch date.',
    ),
    GuideEffect.open,
    GuideDestination(8),
  ),
  GuideButton(
    'manual-item',
    GuideText('ضيفه بنفسك', 'Add it yourself'),
    GuideText('البحث ← مفيش نتيجة', 'Search → No results'),
    GuideText(
      'ضيف الصنف باسمه وسعره وباركوده، أو اختار بند يدوي للبيع السريع واكتب السبب.',
      'Create a catalog item with name, price and barcode, or choose a manual sale item and enter the reason.',
    ),
    GuideText(
      'الصنف الجديد محتاج إضافة بضاعة قبل بيعه. البند اليدوي بيتضاف للفاتورة من غير خصم مخزون.',
      'A new catalog item needs stock before sale. A manual item enters the invoice without reducing stock.',
    ),
    GuideText(
      'البند اليدوي تكلفته وصلاحيته مش معروفين، ومش بيتحسب له ربح معروف.',
      'Manual items have unknown cost and expiry, so their margin is unknown.',
    ),
    GuideEffect.draft,
    GuideDestination(2),
  ),
];
const allGuideButtons = <GuideButton>[
  ...dailyGuideButtons,
  ...guideButtons,
  ...extraGuideButtons,
];

const guideTasks = <GuideTask>[
  GuideTask(
    'daily-sale',
    GuideText('أبيع لصنف موجود أو مش موجود', 'Sell a listed or unlisted item'),
    [
      GuideStep(
        'new-sale',
        GuideText(
          'افتح البيع. امسح الباركود أو دوّر بالاسم، وراجع الصنف والكمية.',
          'Open sales. Scan or search, then check the product and quantity.',
        ),
      ),
      GuideStep(
        'manual-item',
        GuideText(
          'لو مفيش نتيجة، اضغط «ضيفه بنفسك». اختار تسجيل صنف أو بند يدوي حسب احتياجك.',
          'For no results, choose Add it yourself, then create a product or a manual sale line.',
        ),
      ),
      GuideStep(
        'checkout',
        GuideText(
          'راجع إجمالي الفاتورة وطريقة الدفع، وبعدين أكّد البيع مرة واحدة.',
          'Review the invoice total and payment method, then confirm the sale once.',
        ),
      ),
    ],
  ),
  GuideTask(
    'daily-intake',
    GuideText('أضيف البضاعة اللي وصلت', 'Add incoming stock'),
    [
      GuideStep(
        'simple-intake',
        GuideText(
          'اختار الصنف، اكتب الكمية والوحدة والصلاحية، وراجعهم قبل التأكيد.',
          'Choose the product, quantity, unit and expiry, then review before confirming.',
        ),
      ),
    ],
  ),
  GuideTask('daily-shortages', GuideText('أشوف اللي ناقص', 'Check shortages'), [
    GuideStep(
      'daily-shortages',
      GuideText(
        'راجع المتاح وحد الطلب، واكتب طلبك للمورد بالطريقة اللي متعود عليها.',
        'Review usable quantities and reorder levels, then order from your supplier as usual.',
      ),
    ),
  ]),
  GuideTask('daily-expiry', GuideText('أراجع الصلاحية', 'Check expiry'), [
    GuideStep(
      'daily-expiry',
      GuideText(
        'ابدأ بالمنتهي، وبعده اللي قرب ينتهي، وطابق كل تشغيلة على الرف.',
        'Start with expired batches, then expiring batches, and check them on the shelf.',
      ),
    ),
  ]),
  GuideTask('sale', GuideText('أبيع دواء', 'Sell medicine'), [
    GuideStep(
      'new-sale',
      GuideText(
        'افتح الكاشير، وامسح الباركود أو اختار الصنف. راجع التركيز والعبوة والكمية والصلاحية.',
        'Open checkout and scan or choose a product. Check strength, pack, quantity and expiry.',
      ),
    ),
    GuideStep(
      'customer',
      GuideText(
        'لو البيع على الحساب، اختار العميل قبل ما تكمّل.',
        'For a credit sale, choose the customer before continuing.',
      ),
    ),
    GuideStep(
      'checkout',
      GuideText(
        'راجع الفاتورة وطريقة الدفع. اضغط إتمام البيع مرة واحدة.',
        'Review the invoice and payment method. Complete the sale once.',
      ),
    ),
    GuideStep(
      'reprint',
      GuideText(
        'لو الفاتورة اتحفظت والبون مطلعش، افتح الفاتورة وأعد طباعتها.',
        'If the invoice was saved but printing failed, find the invoice and reprint it.',
      ),
    ),
  ]),
  GuideTask('purchase', GuideText('أستلم بضاعة', 'Receive goods'), [
    GuideStep(
      'product',
      GuideText(
        'لو الصنف مش موجود، ضيف بياناته الأول. إضافة الصنف لوحدها مش بتضيف كمية.',
        'If the product is missing, add its details first. The catalog entry alone does not add stock.',
      ),
    ),
    GuideStep(
      'purchase',
      GuideText(
        'اختار المورد ورقم الفاتورة، وضيف الأصناف والتكلفة.',
        'Choose the supplier and invoice reference, then add products and costs.',
      ),
    ),
    GuideStep(
      'save-draft',
      GuideText(
        'راجع البنود واحفظ المسودة. لسه المخزون متغيّرش.',
        'Review the lines and save the draft. Stock is still unchanged.',
      ),
    ),
    GuideStep(
      'confirm-order',
      GuideText(
        'علامة الصح بتوضح تأكيد الطلب بس. متعتبرهاش استلام.',
        'The check icon only marks order confirmation. It is not receipt of goods.',
      ),
    ),
    GuideStep(
      'receive',
      GuideText(
        'لما البضاعة توصل، طابقها بالفاتورة الأصلية وأكّد استلامها من الكاشير.',
        'When goods arrive, match them to the original invoice and receive them at the counter.',
      ),
    ),
  ]),
  GuideTask('shortages', GuideText('أراجع النواقص', 'Review shortages'), [
    GuideStep(
      'shortages',
      GuideText(
        'راجع المتاح والكمية المقترحة والصلاحية. عدّل إعدادات الطلب لو محتاج.',
        'Review usable stock, suggested quantity and expiry. Adjust reorder settings if needed.',
      ),
    ),
    GuideStep(
      'purchase',
      GuideText(
        'صاحب الصيدلية يضغط على الصنف اللي ليه كمية مقترحة عشان يجهّز طلب شراء.',
        'The owner selects a product with a positive suggestion to prepare a purchase draft.',
      ),
    ),
    GuideStep(
      'save-draft',
      GuideText(
        'راجع الطلب واحفظه. الاستلام خطوة تانية لما البضاعة توصل.',
        'Review and save the order. Receipt is a separate step when goods arrive.',
      ),
    ),
  ]),
  GuideTask('returns', GuideText('أعمل مرتجع', 'Handle a return'), [
    GuideStep(
      'return',
      GuideText(
        'افتح الفاتورة الأصلية واختار مرتجع مرتبط. راجع الكمية وحالة الدوا.',
        'Open the original invoice and choose Linked return. Review quantity and condition.',
      ),
    ),
    GuideStep(
      'physical',
      GuideText(
        'لو المرتجع اتطلب عن بُعد، المالك يراجع البضاعة ويأكّد الطلب على الكاشير.',
        'For a remotely requested return, the owner checks the goods and confirms at the counter.',
      ),
    ),
    GuideStep(
      'payment',
      GuideText(
        'لو فيه فلوس هترجع، المالك يسجّل رد النقدية كحركة منفصلة ويربطها بالمرتجع.',
        'If money is due back, the owner records a separate cash refund allocated to the return.',
      ),
    ),
  ]),
  GuideTask('payment', GuideText('أحصّل أو أسدّد', 'Collect or pay money'), [
    GuideStep(
      'payment',
      GuideText(
        'اختار تحصيل عميل أو نوع الحركة المناسب. راجع الطرف والمبلغ والسبب قبل الحفظ.',
        'Choose customer collection or the appropriate movement. Check the party, amount and reason before saving.',
      ),
    ),
    GuideStep(
      'cash-count',
      GuideText(
        'آخر اليوم، المالك يطابق الكاش الفعلي مع المسجّل من التقارير.',
        'At day end, the owner reconciles physical cash with the records in Reports.',
      ),
    ),
  ]),
  GuideTask('import', GuideText('أستورد ملف قديم', 'Import an old file'), [
    GuideStep(
      'import',
      GuideText(
        'هات تصدير XLSX أو CSV من فارمافلاي أو ملف أصناف من المورد. اختار نوع البيانات واربط الأعمدة وراجع الأخطاء والتطابقات.',
        'Get an XLSX or CSV export from Pharmafly or a product file from your supplier. Choose the data type, map columns and review errors and matches.',
      ),
    ),
    GuideStep(
      'import-later',
      GuideText(
        'لو المراجعة لسه مخلصتش، احفظ وكمّل بعدين من نفس الملف.',
        'If review is incomplete, save for later and reopen the same file.',
      ),
    ),
    GuideStep(
      'import-confirm',
      GuideText(
        'لما المراجعة تخلص، أكّد الاستيراد حسب نوع البيانات المختار.',
        'Once review is complete, confirm import for the selected data type.',
      ),
    ),
  ]),
  GuideTask(
    'sync',
    GuideText(
      'الإنترنت قطع / أراجع المزامنة',
      'Offline work / synchronization',
    ),
    [
      GuideStep(
        'sync',
        GuideText(
          'كمّل من غير إنترنت بس لو تفويض الكاشير لسه ساري، لحد ٢٤ ساعة. لو خلص، وصّل الإنترنت وسجّل دخول.',
          'Work offline only while the counter authorization remains valid, up to 24 hours. Reconnect and sign in if it expires.',
        ),
      ),
      GuideStep(
        'mirror',
        GuideText(
          'أثناء التجربة، سجّل كل حركة في فارمافلاي بإيدك واربط رقمها هنا.',
          'During the trial, manually enter each operation in Pharmafly and link its reference here.',
        ),
      ),
      GuideStep(
        'sync',
        GuideText(
          'لما الإنترنت يرجع، اعمل مزامنة وراجع أي حركة محتاجة مراجعة. متحذفش الطابور أو تكرّر البيع.',
          'When internet returns, synchronize and review attention items. Do not delete the queue or repeat the sale.',
        ),
      ),
      GuideStep(
        'export',
        GuideText(
          'صدّر دفتر التجربة لو محتاج تقارن الحركات والمراجع.',
          'Export the trial ledger when you need to compare operations and references.',
        ),
      ),
    ],
  ),
  GuideTask('close', GuideText('أقفل اليوم وأحفظ نسخة', 'Close the day and back up'), [
    GuideStep(
      'cash-count',
      GuideText(
        'عدّ الكاش وراجع الفرق وسجّل المطابقة.',
        'Count cash, review differences and save the reconciliation.',
      ),
    ),
    GuideStep(
      'sync',
      GuideText(
        'راجع الحركات اللي لسه مستنية المزامنة أو محتاجة مراجعة.',
        'Review operations still pending sync or needing attention.',
      ),
    ),
    GuideStep(
      'backup',
      GuideText(
        'احفظ نسخة مشفرة برّه الكمبيوتر واحتفظ بكلمة المرور في مكان تقدر ترجع له.',
        'Save an encrypted copy off this computer and retain its recovery password.',
      ),
    ),
    GuideStep(
      'daily-backup',
      GuideText(
        'لو عايز نسخ يومي، جهّزه وخلي التطبيق مفتوح والقرص متوصل على جهاز الكاشير.',
        'For daily copies, configure backups and keep the app open and drive connected at the counter.',
      ),
    ),
    GuideStep(
      'restore',
      GuideText(
        'جرّب الاستعادة على قاعدة فاضية قبل التشغيل وبعد كده شهريًا؛ مش على قاعدة الشغل.',
        'Test recovery on an empty database before cutover and monthly afterward, not on the working database.',
      ),
    ),
  ]),
];
