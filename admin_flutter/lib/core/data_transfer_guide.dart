import 'workflow_guide.dart';

class TransferGuide {
  final String id;
  final GuideText title, source, importLabel, fields, effect, caution;
  const TransferGuide({
    required this.id,
    required this.title,
    required this.source,
    required this.importLabel,
    required this.fields,
    required this.effect,
    required this.caution,
  });
}

const transferGuides = <TransferGuide>[
  TransferGuide(
    id: 'history',
    title: GuideText('تقرير مبيعات قديم', 'Historical sales report'),
    source: GuideText(
      'في شاشة تقرير المبيعات في فارمافلاي: حدّد الفترة لو محتاج، واضغط «تحويل إلى إكسل». راجع إن الملف فيه كل النتائج، مش الصفحة الظاهرة بس.',
      'In Pharmafly’s sales report, choose a period if needed and select تحويل إلى إكسل (Export to Excel). Check that the file contains all results, not just the visible page.',
    ),
    importLabel: GuideText(
      'أرشيف تاريخي قابل للبحث — بدون ترحيل',
      'Searchable historical archive — no posting',
    ),
    fields: GuideText(
      'مطلوب: مرجع السجل reference، كود الطرف party_id، نوعه party_type بقيمة customer أو supplier، ومبلغ السجل amount. التاريخ date لو موجود يكون YYYY-MM-DD.',
      'Required: reference, party_id, party_type (customer or supplier), and record amount. If date is provided, use YYYY-MM-DD.',
    ),
    effect: GuideText(
      'بيحفظ سجلات قديمة للبحث والمراجعة. مش بيسجّل بيع جديد، ومش بيغيّر مخزونك أو أرصدتك الحالية.',
      'Keeps old records for search and review. Does not post new sales or change current stock or balances.',
    ),
    caution: GuideText(
      'صفوف الكاش اللي كود العميل فيها فاضي مش جاهزة للاستيراد بالشكل ده. متخترعش كود عميل؛ احتفظ بالملف وراجع تجهيزه الأول. إجمالي المبيعات مش رصيد مديونية، فلا تختار «أرصدة افتتاحية» للتقرير ده.',
      'Cash-sale rows with no customer ID are not ready for this importer. Do not invent customer IDs; retain the file and review its preparation first. Sales totals are not outstanding debt: do not import this report as opening balances.',
    ),
  ),
  TransferGuide(
    id: 'products',
    title: GuideText('قائمة الأصناف والباركود', 'Product catalog and barcodes'),
    source: GuideText(
      'هات تصدير الأصناف من فارمافلاي، أو ملف أصناف وباركود من المورد لو بتبدأ من الصفر. راجع الأسعار والعبوات بنفسك.',
      'Get a catalog export from Pharmafly, or a supplier product/barcode file when starting fresh. Verify prices and pack definitions.',
    ),
    importLabel: GuideText('دليل الأصناف فقط', 'Product catalog only'),
    fields: GuideText(
      'مطلوب: اسم الصنف name، سعر الوحدة الأساسية price، وعدد الوحدات الأساسية في العلبة pack_units. ضيف الباركود وكود المصدر والتركيز والشركة لو موجودين. متستخدمش سعر العلبة كسعر وحدة من غير مراجعة.',
      'Required: name, base-unit price, and pack_units. Include barcode, source ID, strength and manufacturer when available. Do not use a pack price as a base-unit price without review.',
    ),
    effect: GuideText(
      'بيضيف بيانات أصناف؛ مش بيضيف كميات مخزون.',
      'Adds catalog entries, not stock quantities.',
    ),
    caution: GuideText(
      'راجع تطابق الأسماء والباركود والعبوات قبل إنشاء صنف جديد. ملف المورد مش دليل على الكمية اللي عندك فعليًا.',
      'Review names, barcodes and pack matches before creating products. A supplier catalog does not establish your actual stock.',
    ),
  ),
  TransferGuide(
    id: 'stockSnapshot',
    title: GuideText('جرد المخزون والتشغيلات', 'Opening stock and batches'),
    source: GuideText(
      'هات تصدير المخزون من فارمافلاي، وطابقه مع الجرد الفعلي والعبوات. استورد الأصناف الأول.',
      'Export stock from Pharmafly and reconcile it to the physical count and packaging. Import the catalog first.',
    ),
    importLabel: GuideText(
      'رصيد مخزون افتتاحي قبل التداول',
      'Opening stock before trading',
    ),
    fields: GuideText(
      'مطلوب: name وprice وpack_units وكمية quantity غير سالبة بالوحدة الأساسية. ضيف رقم التشغيلة batch_number والصلاحية expiry_date والتكلفة cost لو متاحين ومتحقّق منهم.',
      'Required: name, price, pack_units and nonnegative quantity in base units. Include verified batch_number, expiry_date and cost when available.',
    ),
    effect: GuideText(
      'بيجهّز رصيد بداية الشغل. مش فاتورة شراء جديدة.',
      'Establishes opening stock. Does not create a purchase invoice.',
    ),
    caution: GuideText(
      'ده قبل بدء البيع؛ مش طريقة لاستبدال المخزون بعد تسجيل حركات. التشغيلة من غير صلاحية بتتعزل من البيع، والتكلفة الناقصة بتفضل غير معروفة.',
      'Use before trading, not to overwrite stock after transactions exist. Missing-expiry batches are blocked from sale; missing costs remain unknown.',
    ),
  ),
  TransferGuide(
    id: 'suppliers',
    title: GuideText('بيانات الموردين', 'Supplier directory'),
    source: GuideText(
      'اطلب تصدير قائمة الموردين بكود ثابت لكل مورد من فارمافلاي.',
      'Get a Pharmafly supplier directory export with a stable ID for each supplier.',
    ),
    importLabel: GuideText('دليل الموردين', 'Supplier directory'),
    fields: GuideText(
      'مطلوب: كود المصدر source_id واسم المورد name. رقم الموبايل phone والعنوان address لو موجودين.',
      'Required: source_id and name. Include phone and address when available.',
    ),
    effect: GuideText(
      'بيضيف بيانات الموردين عشان تختارهم في الحركات.',
      'Adds suppliers for selection in transactions.',
    ),
    caution: GuideText(
      'القائمة دي مش بتسجّل الفلوس المستحقة للمورد. الأرصدة ليها ملف ونوع استيراد منفصل.',
      'This directory does not establish supplier balances. Those need a separate opening-balance file and import type.',
    ),
  ),
  TransferGuide(
    id: 'customers',
    title: GuideText('بيانات العملاء', 'Customer directory'),
    source: GuideText(
      'هات قائمة العملاء بكود ثابت لكل عميل من فارمافلاي. راجع تكرار الأسماء والأرقام.',
      'Get a Pharmafly customer export with stable customer IDs. Review duplicate names and phone numbers.',
    ),
    importLabel: GuideText('دليل العملاء', 'Customer directory'),
    fields: GuideText(
      'مطلوب: كود المصدر source_id واسم العميل name. رقم الموبايل phone والعنوان address لو موجودين.',
      'Required: source_id and name. Include phone and address when available.',
    ),
    effect: GuideText(
      'بيضيف حسابات العملاء بالبيانات الأساسية.',
      'Adds customer directory entries.',
    ),
    caution: GuideText(
      'استيراد بيانات العميل مش معناه إن مديونيته اتنقلت. استورد رصيد الآجل الصحيح بشكل منفصل.',
      'Importing a customer does not transfer their debt. Import the verified opening credit balance separately.',
    ),
  ),
  TransferGuide(
    id: 'openingBalances',
    title: GuideText(
      'أرصدة العملاء والموردين',
      'Opening customer and supplier balances',
    ),
    source: GuideText(
      'هات تقرير الأرصدة المستحقة في يوم بداية الشغل، مش إجمالي المبيعات أو المشتريات. استورد بيانات العملاء والموردين الأول.',
      'Get outstanding balances as of cutover, not sales or purchase totals. Import customer and supplier directories first.',
    ),
    importLabel: GuideText(
      'أرصدة افتتاحية — بدون حركات مخزون',
      'Opening account balances — no stock movements',
    ),
    fields: GuideText(
      'مطلوب: reference وparty_id وparty_type بقيمة customer أو supplier، والرصيد الفعلي amount. راجع اتجاه الرصيد الموجب أو السالب قبل التأكيد. التاريخ لو موجود يكون YYYY-MM-DD.',
      'Required: reference, party_id, party_type (customer or supplier), and verified amount. Review positive/negative balance direction before confirming. If supplied, date must be YYYY-MM-DD.',
    ),
    effect: GuideText(
      'بيسجّل رصيد الحساب الافتتاحي من غير حركة دواء.',
      'Posts opening account balances without stock movement.',
    ),
    caution: GuideText(
      'ده بيغيّر الحسابات. طابق كل طرف ورصيده، ومتستوردش نفس الرصيد مرتين أو تستخدم إجمالي فواتيره كمديونية.',
      'This changes accounts. Reconcile each party and balance. Do not import balances twice or use invoice totals as outstanding debt.',
    ),
  ),
];

const transferChecks = <GuideText>[
  GuideText(
    'الملف فيه الفترة وكل النتائج اللي محتاجها، مش صفحة واحدة بس.',
    'The file includes the required period and all intended results, not just one page.',
  ),
  GuideText(
    'جهّزت XLSX بورقة واحدة أو CSV بترميز UTF-8؛ لو طلع XLS حفظته كـ XLSX.',
    'Prepared single-sheet XLSX or UTF-8 CSV; converted XLS to XLSX if needed.',
  ),
  GuideText(
    'قسّمت الملف لو أكبر من ٥٠٠٠ صف بيانات أو ٢٠ ميجابايت.',
    'Split the file if it exceeds 5,000 data rows or 20 MB.',
  ),
  GuideText(
    'راجعت الأكواد والمبالغ والتواريخ؛ التواريخ بصيغة YYYY-MM-DD، والخلايا قيم من غير معادلات.',
    'Checked IDs, amounts and dates; dates use YYYY-MM-DD and cells contain values, not formulas.',
  ),
  GuideText(
    'راجعت الحقول المطلوبة فوق، وفاهم إيه اللي هيتغيّر بعد التأكيد.',
    'Reviewed the required fields above and understand the effect of confirmation.',
  ),
];
