import 'dart:math';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:uuid/uuid.dart';
import 'catalog_search.dart';
import 'import_service.dart';
import 'ledger.dart';
import 'pharmacy_rules.dart';
import 'pharmacy_repository.dart';

enum PharmaflyEntityType { items, stock, expiry, sales, purchases }

class PharmaflyImportError {
  final int rowNumber;
  final String identifier;
  final String reason;
  final List<String> rawRow;

  const PharmaflyImportError({
    required this.rowNumber,
    required this.identifier,
    required this.reason,
    required this.rawRow,
  });
}

class PharmaflyImportProgress {
  final String fileName;
  final PharmaflyEntityType entityType;
  final int processedRows;
  final int totalRows;
  final String stage;

  const PharmaflyImportProgress({
    required this.fileName,
    required this.entityType,
    required this.processedRows,
    required this.totalRows,
    required this.stage,
  });

  double get fraction => totalRows <= 0 ? 0 : (processedRows / totalRows).clamp(0.0, 1.0);
}

class PharmaflyImportResult {
  final String fileName;
  final PharmaflyEntityType entityType;
  final int totalRows;
  final int importedCount;
  final int updatedCount;
  final int skippedCount;
  final List<PharmaflyImportError> errors;

  const PharmaflyImportResult({
    required this.fileName,
    required this.entityType,
    required this.totalRows,
    required this.importedCount,
    required this.updatedCount,
    required this.skippedCount,
    required this.errors,
  });

  String toErrorCsv() {
    final rows = <List<dynamic>>[
      ['Row', 'Identifier', 'Error', 'RawData'],
      for (final e in errors)
        [e.rowNumber, e.identifier, e.reason, e.rawRow.join(' | ')],
    ];
    return '\uFEFF${const ListToCsvConverter().convert(rows)}';
  }
}

/// A file that is a PharmaFly report but not one this screen imports (for
/// example the shortages list). A batch import skips it and keeps going.
class PharmaflySkipped implements Exception {
  const PharmaflySkipped(this.message);
  final String message;
  @override
  String toString() => message;
}

class PharmaflyImporter {
  static const int chunkSize = 250;

  /// Blank or pandas-style `Unnamed: 6` headers carry no data (e.g. the empty
  /// spacer columns in takreer el nawa2es) and must never match a field.
  static final RegExp _unnamedHeader = RegExp(r'^unnamed\s*:?\s*\d*$');

  static String _normHeader(String h) {
    final n = searchText(h).trim();
    return _unnamedHeader.hasMatch(n) ? '' : n;
  }

  /// PharmaFly keeps a pseudo item (code 1, "مبيعات غير مكودة", price 0) that
  /// collects uncoded counter sales; its "stock" is a running counter, not goods.
  static bool isPlaceholderItem(String code, String name, num? price) {
    if (price != null && price != 0) return false;
    final n = normalize(name);
    return n.contains(normalize('غير مكودة')) ||
        n.contains(normalize('غير مكوده')) ||
        n.contains(normalize('غير مكود'));
  }

  /// Barcodes arrive with RTL marks and stray spaces (" 6224008838159\u200f",
  /// "62250003885 6 7"); scanners send the digits only.
  static String normalizeBarcode(String raw) {
    final s = _cleanNumStr(raw).replaceAll(RegExp(r'\s+'), '');
    return RegExp(r'^0+$').hasMatch(s) ? '' : s;
  }

  static bool _looksLikeShortages(Set<String> normalized) =>
      normalized.contains(_normHeader('المطلوب')) &&
      normalized.contains(_normHeader('الموجود'));

  /// "asnaf matba3etsh mn 90 youm": items with no sales in 90 days. It lists
  /// only some items with a quantity, so importing it as stock would be wrong.
  static bool _looksLikeSlowMovers(Set<String> normalized) =>
      normalized.contains(_normHeader('qnt')) &&
      normalized.contains(_normHeader('salesprice')) &&
      !normalized.contains(_normHeader('packs'));

  static String _cleanVal(String raw) => raw
      .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '')
      .trim();

  static String _cleanNumStr(String raw) => _cleanVal(raw)
      .replaceAll(',', '')
      .replaceAll('%', '')
      .replaceAllMapped(
        RegExp('[٠-٩]'),
        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
      )
      .trim();

  static num? parseNum(String raw) {
    final s = _cleanNumStr(raw);
    if (s.isEmpty) return null;
    return num.tryParse(s);
  }

  static final Map<PharmaflyEntityType, Map<String, List<String>>> _aliases = {
    PharmaflyEntityType.items: {
      'id': ['كود', 'الكود', 'id', 'code', 'item_id', 'item code'],
      'name': ['اسم الصنف', 'الاسم', 'name', 'item_name', 'item name', 'product name'],
      'sales_price': ['سعر البيع', 'sales_price', 'sales price', 'price', 'public price'],
      'primary_vendor': ['اسم المورد', 'المورد', 'المورد الاساسى', 'المورد الأساسى', 'primary_vendor', 'primary vendor', 'vendor', 'supplier'],
      'discount_pct': ['نسبة الخصم', 'discount_pct', 'discount %', 'discount'],
      'extra_discount': ['خصم اضافى', 'خصم إضافي', 'extra_discount', 'extra discount'],
      'tax': ['الضريبة', 'ضريبة', 'tax', 'tax %'],
      'category': ['تصنيف الصنف', 'فئة التصنيف', 'التصنيف', 'category'],
      'units_per_pack': ['عدد الاجزاء', 'عدد الأجزاء', 'units_per_pack', 'units per pack', 'pack_units', 'parts'],
      'current_balance': ['الرصيد الحالى', 'الرصيد الحالي', 'الرصيد', 'رصيد', 'الكمية', 'الكميه', 'الرصيد المتاح', 'current_balance', 'current balance', 'balance', 'stock', 'quantity', 'qty'],
      'avg_cost': ['متوسط التكلفة', 'سعر التكلفة', 'التكلفة', 'تكلفة', 'avg_cost', 'average cost', 'cost', 'cost price'],
      'avg_cost_pct': ['%متوسط التكلفة', 'avg_cost_pct', 'avg cost %'],
      'barcode': ['الباركود الدولى', 'الباركود الدولي', 'الباركود', 'barcode', 'international barcode'],
    },
    PharmaflyEntityType.stock: {
      'id': ['id', 'كود', 'الكود', 'code', 'item_id', 'item code'],
      'name': ['name', 'اسم الصنف', 'الاسم', 'item_name', 'item name'],
      'sales_price': ['sales price', 'sales_price', 'سعر البيع', 'price'],
      'packs': ['packs', 'العبوات', 'عبوات', 'علب', 'العلب', 'الرصيد', 'رصيد', 'الكمية', 'quantity', 'qty', 'boxes'],
      'units': ['units', 'الوحدات', 'وحدات', 'اجزاء', 'أجزاء', 'الاجزاء', 'شرائط', 'الشرائط', 'شريط', 'strips'],
      'discount_pct': ['نسبة الخصم', 'الخصم %', 'discount_pct', 'discount %', 'discount'],
      'primary_vendor': ['primary vendor', 'primary_vendor', 'المورد الاساسى', 'المورد الأساسى', 'اسم المورد', 'المورد', 'vendor'],
      'category': ['category', 'التصنيف', 'فئة التصنيف', 'تصنيف الصنف'],
      'sales_value': ['sales value', 'sales_value', 'قيمة البيع', 'القيمة'],
      'cost_value': ['cost value', 'cost_value', 'قيمة التكلفة', 'التكلفة'],
      'avg_profit': ['average profit', 'avg_profit', 'متوسط المكسب', 'المكسب'],
      'profit_pct': ['نسبة المكسب', 'profit_pct', 'profit %', 'profit percent'],
      'last_supplier': ['اخر مورد', 'آخر مورد', 'last_supplier', 'last supplier', 'last vendor'],
      'warehouse': ['المخزن', 'warehouse'],
    },
    PharmaflyEntityType.expiry: {
      'item_id': ['id', 'item_id', 'item code', 'كود', 'الكود', 'code'],
      'name': ['اسم الصنف', 'name', 'item_name', 'الاسم'],
      'detail_name': ['اسم الصنف التفصيلى', 'اسم الصنف التفصيلي', 'detail_name', 'detailed name'],
      'sales_price': ['سعر البيع', 'sales_price', 'sales price', 'price'],
      'actual_expiry': ['الصلاحية الفعلية', 'الصلاحية', 'تاريخ الصلاحية', 'تاريخ الانتهاء', 'actual_expiry', 'actual expiry', 'expiry', 'expiry date', 'exp'],
      'packs': ['العبوات', 'عبوات', 'علب', 'العلب', 'packs'],
      'units': ['الوحدات', 'وحدات', 'شرائط', 'الشرائط', 'اجزاء', 'أجزاء', 'units'],
      'sales_value': ['القيمة', 'sales_value', 'sales value', 'value'],
      'primary_vendor': ['المورد الاساسى', 'المورد الأساسى', 'اسم المورد', 'primary_vendor', 'primary vendor', 'vendor'],
      'category': ['فئة التصنيف', 'التصنيف', 'category'],
      'warehouse': ['المخزن', 'warehouse'],
      'default_expiry': ['الصلاحية الافتراضية', 'default_expiry', 'default expiry'],
    },
    PharmaflyEntityType.sales: {
      'sale_id': ['كود البيع', 'sale_id', 'sale id', 'invoice id', 'code'],
      'transaction_type': ['مبيعات؟', 'مبيعات', 'نوع العملية', 'transaction_type', 'transaction type', 'type'],
      'payment_type': ['نوعية البيع', 'payment_type', 'payment type', 'payment method'],
      'customer_id': ['كود العميل', 'customer_id', 'customer id'],
      'customer_name': ['اسم العميل', 'customer_name', 'customer name', 'customer'],
      'profit_1': ['المنتسب 1', 'ربح 1', 'profit_1', 'profit 1'],
      'profit_2': ['المنتسب 2', 'ربح 2', 'profit_2', 'profit 2'],
      'sale_date': ['التاريخ', 'sale_date', 'sale date', 'date'],
      'sale_time': ['الوقت', 'sale_time', 'sale time', 'time'],
      'duration_mins': ['الوقت بالدقائق لانهاء العملية', 'duration_mins', 'duration', 'duration mins'],
      'total': ['المجموع', 'total'],
      'discount': ['الخصم', 'discount'],
      'paid': ['المدفوع', 'paid'],
      'remaining': ['الباقى', 'الباقي', 'remaining', 'balance'],
      'source': ['بواسطة', 'source'],
      'delivery_rep': ['مندوب توصيل الطلبات', 'delivery_rep', 'delivery rep'],
      'user_role': ['المستخدم', 'user_role', 'user role', 'user'],
      'seller_name': ['اسم البائع', 'seller_name', 'seller name', 'seller'],
      'warehouse': ['المخزن', 'warehouse'],
    },
    PharmaflyEntityType.purchases: {
      'invoice_number': ['رقم الفاتورة', 'invoice_number', 'invoice number', 'invoice no'],
      'invoice_date': ['تاريخ الفاتورة', 'invoice_date', 'invoice date', 'date'],
      'operation_type': ['العملية', 'operation_type', 'operation type', 'type'],
      'supplier_name': ['اسم المورد', 'المورد', 'supplier_name', 'supplier name', 'supplier', 'vendor'],
      'printed_total': ['المجموع المطبوع', 'printed_total', 'printed total', 'total'],
      'tax_1_pct': ['1% ضريبة', 'ضريبة 1%', 'tax_1_pct', 'tax 1%', 'tax'],
      'created_by': ['اول ادخال للفاتورة كان بواسطة', 'أول إدخال للفاتورة كان بواسطة', 'created_by', 'created by'],
      'last_modified_by': ['اخر تعديل للفاتورة بواسطة', 'آخر تعديل للفاتورة بواسطة', 'last_modified_by', 'last modified by', 'updated by'],
    },
  };

  static Map<String, int> mapHeaders(
    List<String> headers,
    PharmaflyEntityType type,
  ) {
    final normalized = headers.map(_normHeader).toList();
    final spec = _aliases[type]!;
    final result = <String, int>{};
    for (final entry in spec.entries) {
      final candidateNorms = entry.value.map(_normHeader).toList();
      final idx = normalized.indexWhere(
        (h) => h.isNotEmpty && candidateNorms.contains(h),
      );
      if (idx >= 0) {
        result[entry.key] = idx;
      }
    }
    return result;
  }

  static PharmaflyEntityType? detect(List<String> headers) {
    final normalized = headers.map(_normHeader).where((h) => h.isNotEmpty).toSet();
    // takreer el nawa2es is a shortage list, not catalog data; it goes through
    // the Smart Nawakes importer. Never let the score fallback treat it as items.
    if (_looksLikeShortages(normalized)) return null;
    if (normalized.contains(_normHeader('كود البيع')) ||
        normalized.contains('sale_id') ||
        normalized.contains('sale id')) {
      return PharmaflyEntityType.sales;
    }
    if (normalized.contains(_normHeader('رقم الفاتورة')) ||
        normalized.contains('invoice_number') ||
        normalized.contains('invoice number')) {
      return PharmaflyEntityType.purchases;
    }
    if (normalized.contains(_normHeader('الصلاحية الفعلية')) ||
        normalized.contains('actual_expiry') ||
        normalized.contains('actual expiry')) {
      return PharmaflyEntityType.expiry;
    }
    if (normalized.contains(_normHeader('عدد الاجزاء')) ||
        normalized.contains(_normHeader('الرصيد الحالى')) ||
        normalized.contains('units_per_pack') ||
        normalized.contains('units per pack') ||
        normalized.contains('current_balance')) {
      return PharmaflyEntityType.items;
    }
    if ((normalized.contains('packs') || normalized.contains(_normHeader('العبوات'))) &&
        (normalized.contains('units') || normalized.contains(_normHeader('الوحدات')))) {
      return PharmaflyEntityType.stock;
    }

    // Score-based fallback for custom/English variants
    PharmaflyEntityType? best;
    var bestScore = 0;
    for (final type in PharmaflyEntityType.values) {
      final mapped = mapHeaders(headers, type);
      if (mapped.length > bestScore) {
        bestScore = mapped.length;
        best = type;
      }
    }
    return bestScore >= 3 ? best : null;
  }

  /// Every common Egyptian pharmacy expiry format (see [ExpiryParser]).
  /// A missing or unreadable value returns `isoDate == null`, which the app
  /// shows as "تاريخ صلاحية غير محدد" (needs review) — never as expired.
  static ({String actualExpiry, String? isoDate}) normalizeExpiry(String raw) {
    final parsed = ExpiryParser.parse(raw);
    return (actualExpiry: parsed.display, isoDate: parsed.iso);
  }

  static String? normalizeDate(String raw) {
    final s = _cleanNumStr(raw);
    if (s.isEmpty) return null;
    final iso = RegExp(r'^(\d{4})[/\-](\d{1,2})[/\-](\d{1,2})').firstMatch(s);
    if (iso != null) {
      final y = iso.group(1)!.padLeft(4, '0');
      final m = iso.group(2)!.padLeft(2, '0');
      final d = iso.group(3)!.padLeft(2, '0');
      final candidate = '$y-$m-$d';
      if (DateTime.tryParse(candidate) != null) return candidate;
    }
    final dmy = RegExp(r'^(\d{1,2})[/\-](\d{1,2})[/\-](\d{4})').firstMatch(s);
    if (dmy != null) {
      final d = dmy.group(1)!.padLeft(2, '0');
      final m = dmy.group(2)!.padLeft(2, '0');
      final y = dmy.group(3)!.padLeft(4, '0');
      final candidate = '$y-$m-$d';
      if (DateTime.tryParse(candidate) != null) return candidate;
    }
    return null;
  }

  static String deterministicItemId(String code) =>
      const Uuid().v5(Namespace.url.value, 'pharmafly:item:$code');

  static String deterministicSaleId(String saleId) =>
      const Uuid().v5(Namespace.url.value, 'pharmafly:sale:$saleId');

  static String deterministicCustomerId(String key) =>
      const Uuid().v5(Namespace.url.value, 'pharmafly:customer:$key');

  static String deterministicPurchaseId(
    String invoiceNo,
    String supplier, {
    String invoiceDate = '',
    double printedTotal = 0,
  }) =>
      const Uuid().v5(
        Namespace.url.value,
        'pharmafly:purchase:$invoiceNo:${normalize(supplier)}:$invoiceDate:${printedTotal.toStringAsFixed(2)}',
      );

  static Future<PharmaflyImportResult> importFile({
    required String fileName,
    required Uint8List bytes,
    required PharmacyRepository repo,
    PharmaflyEntityType? overrideType,
    void Function(PharmaflyImportProgress)? onProgress,
  }) async {
    repo.check(physical: true, administrative: true);

    final table = ImportService.read(fileName, bytes, decodeExcelDates: true);
    if (table.length < 2) {
      throw ArgumentError('الملف فارغ ولا يحتوي على بيانات');
    }

    final headers = table.first.map(_cleanVal).toList();
    final headerSet = headers.map(_normHeader).toSet();
    if (overrideType == null && _looksLikeShortages(headerSet)) {
      throw const PharmaflySkipped(
        'ده تقرير النواقص، فاتخطيناه. استورده من «استيراد النواقص الذكي» علشان يتسجل كطلبات نواقص.',
      );
    }
    if (overrideType == null && _looksLikeSlowMovers(headerSet)) {
      throw const PharmaflySkipped(
        'ده تقرير الأصناف اللي ما اتباعتش من ٩٠ يوم، وده تقرير للمتابعة مش رصيد، فاتخطيناه. الرصيد بييجي من تقرير المخزون.',
      );
    }
    final type = overrideType ?? detect(headers);
    if (type == null) {
      throw ArgumentError(
        'تعذر التعرف على نوع ملف فارمافلاي تلقائياً.',
      );
    }

    final cols = mapHeaders(headers, type);
    final dataRows = <({int rowNum, List<String> cells})>[];
    for (var i = 1; i < table.length; i++) {
      if (table[i].any((c) => _cleanVal(c).isNotEmpty)) {
        dataRows.add((rowNum: i + 1, cells: table[i]));
      }
    }

    onProgress?.call(
      PharmaflyImportProgress(
        fileName: fileName,
        entityType: type,
        processedRows: 0,
        totalRows: dataRows.length,
        stage: 'preparing',
      ),
    );

    String cell(List<String> row, String field) {
      final idx = cols[field];
      if (idx == null || idx < 0 || idx >= row.length) return '';
      return _cleanVal(row[idx]);
    }

    // Track working products & documents to support upsert without intra-file duplicates
    final productByCode = <String, Product>{};
    final productById = <String, Product>{};
    for (final p in repo.products) {
      if (p.id == 'demo-product') continue;
      productById[p.id] = p;
      final code = _cleanNumStr('${p.data['source_id'] ?? ''}');
      if (code.isNotEmpty) productByCode[code] = p;
    }
    final existingDocIds = {for (final d in repo.documents) '${d['id']}': d};
    final existingCustomers = {
      for (final c in await repo.db.list('customer')) '${c['id']}': c,
    };
    final seenCustomers = <String, Json>{};

    var imported = 0;
    var updated = 0;
    var skipped = 0;
    final errors = <PharmaflyImportError>[];
    final pendingChanges = <Json>[];

    Future<void> flushChunk(int processed) async {
      if (pendingChanges.isEmpty) return;
      final batch = List<Json>.from(pendingChanges);
      pendingChanges.clear();
      await repo.importPharmaflyBatch(
        batch,
        importType: type.name,
        fileName: fileName,
        // Reloading 20k+ products after every 250-row chunk made big
        // catalogs take minutes; the importer keeps its own working maps
        // and reloads once at the end.
        reloadAfter: false,
      );
      onProgress?.call(
        PharmaflyImportProgress(
          fileName: fileName,
          entityType: type,
          processedRows: processed,
          totalRows: dataRows.length,
          stage: 'importing',
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    if (type == PharmaflyEntityType.expiry) {
      // Group expiry batches by item code so each product gets a single consolidated update
      final grouped = <String, List<({int rowNum, List<String> cells})>>{};
      for (final entry in dataRows) {
        final code = _cleanNumStr(cell(entry.cells, 'item_id'));
        if (code.isEmpty) {
          errors.add(
            PharmaflyImportError(
              rowNumber: entry.rowNum,
              identifier: '',
              reason: 'Missing item ID / كود الصنف مفقود',
              rawRow: entry.cells,
            ),
          );
          skipped++;
          continue;
        }
        grouped.putIfAbsent(code, () => []).add(entry);
      }

      var processed = 0;
      for (final g in grouped.entries) {
        final code = g.key;
        final rowsForCode = g.value;
        final firstCells = rowsForCode.first.cells;
        if (isPlaceholderItem(
          code,
          cell(firstCells, 'name'),
          parseNum(cell(firstCells, 'sales_price')),
        )) {
          skipped += rowsForCode.length;
          processed += rowsForCode.length;
          continue;
        }
        final existing = productByCode[code] ?? productById[deterministicItemId(code)];
        final id = existing?.id ?? deterministicItemId(code);
        final rawName = cell(firstCells, 'name');
        final rawDetail = cell(firstCells, 'detail_name');
        final name = [
          rawName,
          rawDetail,
          existing?.name ?? '',
        ].firstWhere(isValidProductName, orElse: () => '');
        if (name.isEmpty) {
          if (rawName.isEmpty) {
            for (final r in rowsForCode) {
              errors.add(
                PharmaflyImportError(
                  rowNumber: r.rowNum,
                  identifier: code,
                  reason: 'Missing item name / اسم الصنف مفقود',
                  rawRow: r.cells,
                ),
              );
              skipped++;
            }
          } else {
            skipped += rowsForCode.length;
          }
          processed += rowsForCode.length;
          continue;
        }

        final packUnits = existing?.pack ?? 1;
        final parsedPrice = parseNum(cell(firstCells, 'sales_price'));
        final packPriceMinor = parsedPrice != null && parsedPrice >= 0
            ? (parsedPrice * 100).round()
            : (existing?.data['pack_price_minor'] as int? ?? 0);
        final unitPriceMinor = packUnits > 0
            ? (packPriceMinor / packUnits).round()
            : packPriceMinor;

        final newBatches = <Json>[];
        final batchCounts = <String, int>{};
        for (final r in rowsForCode) {
          final rawActual = cell(r.cells, 'actual_expiry');
          final normExp = normalizeExpiry(rawActual);
          final rawDef = cell(r.cells, 'default_expiry');
          final normDef = normalizeExpiry(rawDef);
          final packs = max(0, (parseNum(cell(r.cells, 'packs')) ?? 0).toInt());
          final units = max(0, (parseNum(cell(r.cells, 'units')) ?? 0).toInt());
          final qty = packs * packUnits + units;
          if (normExp.actualExpiry.isEmpty && qty <= 0) {
            skipped++;
            continue;
          }
          final keySuffix = normExp.actualExpiry.isNotEmpty
              ? normExp.actualExpiry
              : 'UNKNOWN';
          final dup = (batchCounts[keySuffix] ?? 0) + 1;
          batchCounts[keySuffix] = dup;
          final batchId = dup == 1
              ? 'pf-exp-$code-$keySuffix'
              : 'pf-exp-$code-$keySuffix-$dup';
          final salesVal = parseNum(cell(r.cells, 'sales_value'))?.toDouble();
          final vendor = cell(r.cells, 'primary_vendor');
          final wh = cell(r.cells, 'warehouse');
          newBatches.add({
            'id': batchId,
            'batch_number': normExp.actualExpiry.isNotEmpty
                ? normExp.actualExpiry
                : 'EXP-$code',
            'quantity': qty,
            'packs': packs,
            'units': units,
            'expiry_date': normExp.isoDate,
            'actual_expiry': normExp.actualExpiry,
            if (normDef.actualExpiry.isNotEmpty)
              'default_expiry': normDef.actualExpiry
            else if (normExp.actualExpiry.isNotEmpty)
              'default_expiry': normExp.actualExpiry,
            'sales_value': ?salesVal,
            if (vendor.isNotEmpty) 'last_supplier': vendor,
            if (wh.isNotEmpty) 'warehouse': wh,
            'cost_minor': existing?.batches.firstOrNull?['cost_minor'] ?? existing?.data['cost_minor'],
          });
        }

        final detailName = cell(firstCells, 'detail_name');
        final vendor = cell(firstCells, 'primary_vendor');
        final category = cell(firstCells, 'category');
        final warehouse = cell(firstCells, 'warehouse');
        final nextVersion = (existing?.version ?? 0) + 1;
        final aliases = <String>{
          ...(existing?.data['aliases'] as List? ?? []).cast<String>(),
          if (detailName.isNotEmpty) detailName,
        };

        final record = <String, dynamic>{
          ...?existing?.data,
          'id': id,
          'source_id': code,
          'name': name,
          if (detailName.isNotEmpty) 'detail_name': detailName,
          'pack_units': packUnits,
          'price_minor': unitPriceMinor,
          'pack_price_minor': packPriceMinor,
          if (vendor.isNotEmpty) 'primary_vendor': vendor,
          if (vendor.isNotEmpty && (existing?.data['supplier'] ?? '').toString().isEmpty)
            'supplier': vendor,
          if (category.isNotEmpty) 'category': category,
          if (warehouse.isNotEmpty) 'warehouse': warehouse,
          'aliases': aliases.toList(),
          'batches': newBatches,
          'version': nextVersion,
        };

        if (existing == null) {
          imported++;
        } else {
          updated++;
        }
        final updatedProd = Product(record);
        productByCode[code] = updatedProd;
        productById[id] = updatedProd;
        pendingChanges.add({
          'kind': 'product',
          'before_version': existing?.version ?? 0,
          'record': record,
        });
        processed += rowsForCode.length;
        if (pendingChanges.length >= chunkSize) {
          await flushChunk(processed);
        }
      }
      await flushChunk(dataRows.length);
    } else {
      final seenInChunk = <String>{};
      for (var i = 0; i < dataRows.length; i++) {
        final entry = dataRows[i];
        final row = entry.cells;
        try {
          if (type == PharmaflyEntityType.items ||
              type == PharmaflyEntityType.stock) {
            final code = _cleanNumStr(cell(row, 'id'));
            final rawName = cell(row, 'name');
            if (code.isEmpty || rawName.isEmpty) {
              throw FormatException('الكود أو الاسم مفقود');
            }
            final existing =
                productByCode[code] ?? productById[deterministicItemId(code)];
            final name = isValidProductName(rawName)
                ? rawName
                : (isValidProductName(existing?.name) ? existing!.name : '');
            if (name.isEmpty) {
              skipped++;
              continue;
            }
            if (isPlaceholderItem(code, name, parseNum(cell(row, 'sales_price')))) {
              skipped++;
              continue;
            }
            final id = existing?.id ?? deterministicItemId(code);

            final parsedPack = type == PharmaflyEntityType.items
                ? (parseNum(cell(row, 'units_per_pack'))?.toInt() ?? 0)
                : (existing?.pack ?? 1);
            final packUnits = parsedPack > 0 ? parsedPack : (existing?.pack ?? 1);

            final rawPrice = parseNum(cell(row, 'sales_price'));
            if (rawPrice == null || !rawPrice.isFinite || rawPrice < 0) {
              throw FormatException('سعر البيع غير صالح');
            }
            final packPriceMinor = (rawPrice * 100).round();
            final unitPriceMinor = packUnits > 0
                ? (packPriceMinor / packUnits).round()
                : packPriceMinor;

            // A sheet without a quantity column must never wipe stock to 0.
            final hasQuantityColumn = type == PharmaflyEntityType.items
                ? cols.containsKey('current_balance')
                : (cols.containsKey('packs') || cols.containsKey('units'));
            late final int packs;
            late final int units;
            if (type == PharmaflyEntityType.items) {
              (packs, units) = parsePacksUnits(
                cell(row, 'current_balance'),
                unitsPerPack: packUnits,
              );
            } else {
              final rawPacks = cell(row, 'packs');
              final (p0, u0) = rawPacks.contains(':')
                  ? parsePacksUnits(rawPacks, unitsPerPack: packUnits)
                  : (max(0, (parseNum(rawPacks) ?? 0).toInt()), 0);
              packs = p0;
              units = u0 + max(0, (parseNum(cell(row, 'units')) ?? 0).toInt());
            }
            final totalBase = packs * packUnits + units;

            final primaryVendor = cell(row, 'primary_vendor');
            final lastSupplier = cell(row, 'last_supplier');
            final category = cell(row, 'category');
            final warehouse = cell(row, 'warehouse');
            final barcode = normalizeBarcode(cell(row, 'barcode'));

            final avgCost = parseNum(cell(row, 'avg_cost'))?.toDouble();
            final avgCostPct = parseNum(cell(row, 'avg_cost_pct'))?.toDouble();
            final discountPct = parseNum(cell(row, 'discount_pct'))?.toDouble();
            final extraDiscount = parseNum(cell(row, 'extra_discount'))?.toDouble();
            final tax = parseNum(cell(row, 'tax'))?.toDouble();

            final salesValue = parseNum(cell(row, 'sales_value'))?.toDouble();
            final costValue = parseNum(cell(row, 'cost_value'))?.toDouble();
            final avgProfit = parseNum(cell(row, 'avg_profit'))?.toDouble();
            final profitPct = parseNum(cell(row, 'profit_pct'))?.toDouble();

            // Cost: invoice/report value first (exact). PharmaFly writes 0 when
            // it does not know, so 0 counts as missing. Otherwise estimate
            // from the discount %, then from the default pharmacy margin.
            num? unitCostMinor = existing?.data['cost_source'] == null ||
                    existing?.data['cost_source'] == CostSource.actual.name
                ? existing?.data['cost_minor'] as num?
                : null;
            if (avgCost != null && avgCost > 0) {
              unitCostMinor = (avgCost * 100) / packUnits;
            } else if (costValue != null && costValue > 0 && totalBase > 0) {
              unitCostMinor = (costValue * 100) / totalBase;
            }
            final costEstimate = PricingRules.estimate(
              unitPriceMinor: unitPriceMinor,
              knownUnitCostMinor: unitCostMinor,
              discountPct: discountPct ??
                  (existing?.data['discount_pct'] as num?),
              imported: PricingRules.looksImported(
                category.isNotEmpty ? category : existing?.category,
                primaryVendor.isNotEmpty ? primaryVendor : existing?.primaryVendor,
              ),
            );
            unitCostMinor = costEstimate.source == CostSource.unknown
                ? unitCostMinor
                : costEstimate.unitCostMinor;
            // The file had a cost but PricingRules rejected it as a typo
            // (e.g. avg cost 41,008 for an 18.60 item). Keep the raw figure
            // out of the record too, or the stock report shows it.
            final fileCostRejected =
                costEstimate.source != CostSource.actual &&
                ((avgCost ?? 0) > 0 || (costValue ?? 0) > 0);
            // PharmaFly writes negative stock (oversold items) with negative
            // values; the app keeps 0 on hand, so those values would be wrong.
            final noStockValues =
                hasQuantityColumn && totalBase <= 0;
            // Discounts outside 0–100 are data-entry typos (-103266.667).
            num? pct(double? v) => v != null && v >= 0 && v < 100 ? v : null;

            // Preserve verified expiry batches if present; otherwise sync balance batch
            var batches = existing?.batches ?? <Json>[];
            final hasExpiryBatches = batches.any(
              (b) =>
                  !(b['id'] as String? ?? '').startsWith('pf-bal-') &&
                  b['expiry_date'] != null,
            );
            if (!hasExpiryBatches && hasQuantityColumn) {
              batches = totalBase > 0
                  ? [
                      {
                        'id': 'pf-bal-$code',
                        'batch_number': 'OPENING-$code',
                        'quantity': totalBase,
                        'expiry_date': null,
                        'actual_expiry': '',
                        'cost_minor': unitCostMinor,
                      },
                    ]
                  : <Json>[];
            }

            final nextVersion = (existing?.version ?? 0) + 1;
            final record = <String, dynamic>{
              ...?existing?.data,
              'id': id,
              'source_id': code,
              'name': name,
              if (barcode.isNotEmpty) 'barcode': barcode,
              'pack_units': packUnits,
              'price_minor': unitPriceMinor,
              'pack_price_minor': packPriceMinor,
              'cost_minor': ?unitCostMinor,
              'cost_source': costEstimate.source.name,
              if (primaryVendor.isNotEmpty) ...{
                'primary_vendor': primaryVendor,
                'supplier': primaryVendor,
                'manufacturer': primaryVendor,
              },
              if (lastSupplier.isNotEmpty) ...{
                'last_supplier': lastSupplier,
                'last_vendor': lastSupplier,
              },
              if (category.isNotEmpty) 'category': category,
              if (warehouse.isNotEmpty) 'warehouse': warehouse,
              'discount_pct': ?pct(discountPct),
              'extra_discount': ?pct(extraDiscount),
              'tax': ?tax,
              'avg_cost': ?avgCost,
              'avg_cost_pct': ?avgCostPct,
              'sales_value': ?salesValue,
              'cost_value': ?costValue,
              'average_profit': ?avgProfit,
              'profit_percent': ?profitPct,
              if (hasQuantityColumn) 'current_packs': packs,
              if (hasQuantityColumn) 'current_units': units,
              'min_stock_alert': existing?.data['min_stock_alert'] ?? 5,
              'batches': batches,
              'version': nextVersion,
            };
            // Also clears bad values an earlier import left in `existing`.
            if (discountPct != null && pct(discountPct) == null) {
              record.remove('discount_pct');
            }
            if (extraDiscount != null && pct(extraDiscount) == null) {
              record.remove('extra_discount');
            }
            if (fileCostRejected) {
              for (final k in const [
                'avg_cost',
                'avg_cost_pct',
                'cost_value',
                'average_profit',
                'profit_percent',
              ]) {
                record.remove(k);
              }
            }
            if (noStockValues) {
              for (final k in const [
                'sales_value',
                'cost_value',
                'average_profit',
                'profit_percent',
              ]) {
                record.remove(k);
              }
            }

            if (seenInChunk.contains(id)) {
              pendingChanges.removeWhere((c) => (c['record'] as Json)['id'] == id);
            } else {
              seenInChunk.add(id);
              if (existing == null) {
                imported++;
              } else {
                updated++;
              }
            }
            final updatedProd = Product(record);
            productByCode[code] = updatedProd;
            productById[id] = updatedProd;
            pendingChanges.add({
              'kind': 'product',
              'before_version': existing?.version ?? 0,
              'record': record,
            });
          } else if (type == PharmaflyEntityType.sales) {
            final saleId = _cleanNumStr(cell(row, 'sale_id'));
            if (saleId.isEmpty) {
              throw FormatException('كود البيع مفقود');
            }
            final id = deterministicSaleId(saleId);
            final total = parseNum(cell(row, 'total'))?.toDouble() ?? 0;
            final discount = parseNum(cell(row, 'discount'))?.toDouble() ?? 0;
            final paid = parseNum(cell(row, 'paid'))?.toDouble() ?? total;
            final remaining = parseNum(cell(row, 'remaining'))?.toDouble() ?? 0;
            final saleDate = normalizeDate(cell(row, 'sale_date')) ??
                DateTime.now().toIso8601String().substring(0, 10);
            final txType = cell(row, 'transaction_type');
            final existing = existingDocIds[id];
            final nextVersion = (existing?['version'] as int? ?? 0) + 1;
            final rawCustCode = _cleanNumStr(cell(row, 'customer_id'));
            final rawCustName = cell(row, 'customer_name');
            final normCustName = normalize(rawCustName);
            const cashPlaceholders = {
              'نقدي',
              'نقدى',
              'عميل نقدي',
              'عميل نقدى',
              'cash',
            };
            final hasRealCustName =
                rawCustName.isNotEmpty &&
                !cashPlaceholders.contains(normCustName);
            final hasRealCustCode =
                rawCustCode.isNotEmpty && rawCustCode != '0';
            String? custId;
            if (hasRealCustCode || hasRealCustName) {
              final custKey =
                  hasRealCustCode ? rawCustCode : 'name:$normCustName';
              custId = deterministicCustomerId(custKey);
              if (!seenCustomers.containsKey(custId)) {
                final existingCust = existingCustomers[custId];
                final resolvedCustName = hasRealCustName
                    ? rawCustName
                    : ('${existingCust?['name'] ?? ''}'.trim().isNotEmpty
                          ? '${existingCust!['name']}'
                          : rawCustCode);
                final custVersion = (existingCust?['version'] as int? ?? 0) + 1;
                final custRec = <String, dynamic>{
                  ...?existingCust,
                  'id': custId,
                  if (hasRealCustCode) 'source_id': rawCustCode,
                  'name': resolvedCustName,
                  'phone': '${existingCust?['phone'] ?? ''}',
                  'version': custVersion,
                };
                seenCustomers[custId] = custRec;
                existingCustomers[custId] = custRec;
                pendingChanges.add({
                  'kind': 'customer',
                  'before_version': existingCust?['version'] ?? 0,
                  'record': custRec,
                });
              }
            }

            final record = <String, dynamic>{
              ...?existing,
              'id': id,
              'type': 'pharmafly_sale',
              'sale_id': saleId,
              'reference': saleId,
              'transaction_type': txType.isEmpty ? 'مبيعات' : txType,
              'payment_type': cell(row, 'payment_type'),
              'party_id': ?custId,
              'customer_id': rawCustCode,
              'customer_name': rawCustName,
              'profit_1': cell(row, 'profit_1'),
              'profit_2': cell(row, 'profit_2'),
              'sale_date': saleDate,
              'sale_time': cell(row, 'sale_time'),
              'duration_mins': parseNum(cell(row, 'duration_mins'))?.toDouble() ?? 0,
              'total': total,
              'discount': discount,
              'paid': paid,
              'remaining': remaining,
              'total_minor': (total * 100).round(),
              'discount_minor': (discount * 100).round(),
              'paid_minor': (paid * 100).round(),
              'remaining_minor': (remaining * 100).round(),
              'source': cell(row, 'source').isEmpty ? 'POS' : cell(row, 'source'),
              'delivery_rep': cell(row, 'delivery_rep'),
              'user_role': cell(row, 'user_role'),
              'seller_name': cell(row, 'seller_name'),
              'warehouse': cell(row, 'warehouse').isEmpty ? 'Main' : cell(row, 'warehouse'),
              'at': '${saleDate}T00:00:00Z',
              'version': nextVersion,
            };

            if (seenInChunk.contains(id)) {
              pendingChanges.removeWhere((c) => (c['record'] as Json)['id'] == id);
            } else {
              seenInChunk.add(id);
              if (existing == null) {
                imported++;
              } else {
                updated++;
              }
            }
            existingDocIds[id] = record;
            pendingChanges.add({
              'kind': 'document',
              'before_version': existing?['version'] ?? 0,
              'record': record,
            });
          } else if (type == PharmaflyEntityType.purchases) {
            final invNo = _cleanNumStr(cell(row, 'invoice_number'));
            if (invNo.isEmpty) {
              throw FormatException('رقم الفاتورة مفقود');
            }
            final supplierName = cell(row, 'supplier_name');
            final printedTotal = parseNum(cell(row, 'printed_total'))?.toDouble() ?? 0;
            final tax1 = parseNum(cell(row, 'tax_1_pct'))?.toDouble() ?? 0;
            final invDate = normalizeDate(cell(row, 'invoice_date')) ??
                DateTime.now().toIso8601String().substring(0, 10);
            final id = deterministicPurchaseId(
              invNo,
              supplierName,
              invoiceDate: invDate,
              printedTotal: printedTotal,
            );
            final opType = cell(row, 'operation_type');
            final existing = existingDocIds[id];
            final nextVersion = (existing?['version'] as int? ?? 0) + 1;

            final record = <String, dynamic>{
              ...?existing,
              'id': id,
              'type': 'pharmafly_purchase',
              'invoice_number': invNo,
              'reference': invNo,
              'invoice_date': invDate,
              'operation_type': opType.isEmpty ? 'مشتريات' : opType,
              // Header-only PharmaFly history: no lines, no stock or supplier
              // balance effect. Returns (مرتجعات) keep PharmaFly's "~" number
              // and negative printed total.
              'archive': true,
              'is_return': normalize(opType).contains(normalize('مرتجع')) ||
                  invNo.startsWith('~') ||
                  printedTotal < 0,
              'supplier_name': supplierName,
              'printed_total': printedTotal,
              'tax_1_pct': tax1,
              'total_minor': (printedTotal * 100).round(),
              'printed_total_minor': (printedTotal * 100).round(),
              'tax_minor': (tax1 * 100).round(),
              'tax_1_pct_minor': (tax1 * 100).round(),
              if (cell(row, 'created_by').isNotEmpty)
                'created_by': cell(row, 'created_by'),
              if (cell(row, 'last_modified_by').isNotEmpty)
                'last_modified_by': cell(row, 'last_modified_by'),
              'at': '${invDate}T00:00:00Z',
              'version': nextVersion,
            };

            if (seenInChunk.contains(id)) {
              pendingChanges.removeWhere((c) => (c['record'] as Json)['id'] == id);
            } else {
              seenInChunk.add(id);
              if (existing == null) {
                imported++;
              } else {
                updated++;
              }
            }
            existingDocIds[id] = record;
            pendingChanges.add({
              'kind': 'document',
              'before_version': existing?['version'] ?? 0,
              'record': record,
            });
          }
        } catch (e) {
          skipped++;
          errors.add(
            PharmaflyImportError(
              rowNumber: entry.rowNum,
              identifier: row.isNotEmpty ? _cleanVal(row.first) : '',
              reason: e.toString().replaceFirst('FormatException: ', ''),
              rawRow: row,
            ),
          );
        }

        if (pendingChanges.length >= chunkSize) {
          seenInChunk.clear();
          await flushChunk(i + 1);
        }
      }
      await flushChunk(dataRows.length);
    }
    await repo.reload();

    return PharmaflyImportResult(
      fileName: fileName,
      entityType: type,
      totalRows: dataRows.length,
      importedCount: imported,
      updatedCount: updated,
      skippedCount: skipped,
      errors: errors,
    );
  }
}
