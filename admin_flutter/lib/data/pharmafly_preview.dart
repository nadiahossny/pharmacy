import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'catalog_search.dart';
import 'import_service.dart';
import 'ledger.dart';
import 'local_database.dart';

enum LegacyReportKind {
  catalog,
  stock,
  expiry,
  shortages,
  sales,
  purchases,
  inactive,
}

class LegacyReport {
  final Json data;
  LegacyReport(this.data);
  String get id => data['id'] as String;
  String get name => data['name'] as String;
  LegacyReportKind get kind =>
      LegacyReportKind.values.byName(data['kind'] as String);
  late final List<String> headers = (data['headers'] as List).cast<String>();
  late final List<List<String>> rows = (data['rows'] as List)
      .map((r) => (r as List).cast<String>())
      .toList();
  String get asOf => data['as_of'] as String? ?? '';
  int sourceRow(int index) =>
      (data['source_rows'] as List?)?.elementAtOrNull(index) as int? ??
      index + 2;
}

class PharmaflyPreview {
  static String clean(String s) => searchText(s).trim();
  static num? number(String s) => num.tryParse(clean(s).replaceAll(',', ''));
  static LegacyReportKind detect(List<String> headers) {
    if (headers.contains('كود البيع')) return LegacyReportKind.sales;
    if (headers.contains('رقم الفاتورة')) return LegacyReportKind.purchases;
    if (headers.contains('عدد الاجزاء')) return LegacyReportKind.catalog;
    if (headers.contains('المطلوب')) return LegacyReportKind.shortages;
    if (headers.contains('الصلاحية الفعلية')) return LegacyReportKind.expiry;
    if (headers.contains('Packs')) return LegacyReportKind.stock;
    if (headers.contains('Qnt')) return LegacyReportKind.inactive;
    throw ArgumentError(
      'تقرير غير معروف. اختار تصدير فارمافلاي الأصلي.',
    );
  }

  static Future<LegacyReport> parse(
    String name,
    Uint8List bytes, {
    String asOf = '',
  }) async {
    final excelDates = <String, String>{};
    final table = ImportService.read(
      name,
      bytes,
      decodeExcelDates: true,
      onExcelDateDecoded: (reference, raw) => excelDates[reference] = raw,
    );
    if (table.length < 2) throw ArgumentError('الملف فاضي');
    final headers = table.first
        .map((v) => v.replaceAll(RegExp(r'[\u200e\u200f]'), '').trim())
        .toList();
    final hash = (await Sha256().hash(
      bytes,
    )).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final kind = detect(headers);
    final requiredColumns = switch (kind) {
      LegacyReportKind.catalog => {
        0: 'كود',
        1: 'اسم الصنف',
        2: 'سعر البيع',
        8: 'عدد الاجزاء',
        12: 'الباركود الدولى',
      },
      LegacyReportKind.stock => {0: 'ID', 1: 'Name', 3: 'Packs', 4: 'Units'},
      LegacyReportKind.expiry => {
        0: 'ID',
        1: 'اسم الصنف',
        4: 'الصلاحية الفعلية',
        5: 'العبوات',
        6: 'الوحدات',
      },
      LegacyReportKind.shortages => {
        1: 'الكود',
        2: 'الاسم',
        3: 'المطلوب',
        7: 'الموجود',
        9: 'المورد',
      },
      LegacyReportKind.sales => {
        0: 'كود البيع',
        7: 'التاريخ',
        10: 'المجموع',
        11: 'الخصم',
      },
      LegacyReportKind.purchases => {
        0: 'رقم الفاتورة',
        1: 'تاريخ الفاتورة',
        2: 'العملية',
      },
      LegacyReportKind.inactive => {
        0: 'ID',
        1: 'Name',
        2: 'SalesPrice',
        3: 'Qnt',
      },
    };
    if (requiredColumns.entries.any(
      (e) => headers.elementAtOrNull(e.key) != e.value,
    )) {
      throw ArgumentError(
        'ترتيب أعمدة التقرير مختلف؛ استخدم التصدير الأصلي لمراجعة الربط.',
      );
    }
    final rows = <List<String>>[];
    final sourceRows = <int>[];
    // Review batches are bounded independently of the posting importer.
    for (var start = 1; start < table.length; start += 500) {
      for (var i = start; i < table.length && i < start + 500; i++) {
        if (table[i].any((c) => c.trim().isNotEmpty)) {
          rows.add(table[i]);
          sourceRows.add(i + 1);
        }
      }
      await Future<void>.delayed(Duration.zero);
    }
    return LegacyReport({
      'id': 'preview-$hash',
      'checksum': hash,
      'name': name,
      'kind': kind.name,
      'headers': headers,
      'rows': rows,
      'source_rows': sourceRows,
      'excel_date_cells': excelDates,
      'as_of': asOf,
      'local_only': true,
    });
  }

  static Future<void> saveLocal(LocalDatabase db, LegacyReport report) async {
    await db.put('legacy_preview', report.data);
    // Deliberately no ledger mutation, command, snapshot merge, or outbox entry.
  }

  static Future<List<LegacyReport>> loadLocal(LocalDatabase db) async =>
      (await db.list('legacy_preview')).map(LegacyReport.new).toList();

  static List<Json> reconcile(List<LegacyReport> reports, {DateTime? now}) {
    final date = now ?? DateTime.now();
    final issues = <Json>[];
    LegacyReport? find(LegacyReportKind kind) =>
        reports.where((r) => r.kind == kind).lastOrNull;
    final catalog = find(LegacyReportKind.catalog),
        stock = find(LegacyReportKind.stock),
        expiry = find(LegacyReportKind.expiry);
    final parts = <String, num>{};
    if (catalog != null) {
      for (final row in catalog.rows) {
        final p = number(row[8]);
        if (p == null || p <= 0 || p % 1 != 0) {
          issues.add({
            'type': 'units',
            'code': clean(row[0]),
            'name': row[1],
            'detail': 'عدد الأجزاء محتاج مراجعة',
          });
          continue;
        }
        parts[clean(row[0])] = p;
        final price = number(row[2]);
        if (price != null &&
            ((price * 100 / p) - (price * 100 / p).round()).abs() > 0.000001) {
          issues.add({
            'type': 'price',
            'code': clean(row[0]),
            'name': row[1],
            'detail':
                'سعر الجزء مش محسوم بالقروش؛ سعر العلبة محفوظ',
          });
        }
      }
    }
    final totals = <String, num>{},
        batches = <String, num>{},
        names = <String, String>{};
    if (stock != null && catalog != null) {
      for (final r in stock.rows) {
        final code = clean(r[0]);
        names[code] = r[1];
        final p = parts[code], packs = number(r[3]), units = number(r[4]);
        if (p == null || packs == null || units == null) {
          issues.add({
            'type': 'units',
            'code': code,
            'name': r[1],
            'detail': 'تعذر ربط الكمية بالأجزاء',
          });
          continue;
        }
        totals[code] = (totals[code] ?? 0) + packs * p + units;
      }
    }
    if (expiry != null) {
      for (final r in expiry.rows) {
        final code = clean(r[0]), text = clean(r[4]);
        final p = parts[code];
        if (p != null) {
          batches[code] =
              (batches[code] ?? 0) +
              (number(r[5]) ?? 0) * p +
              (number(r[6]) ?? 0);
        }
        if (!RegExp(r'^\d{4}/(0[1-9]|1[0-2])$').hasMatch(text)) {
          issues.add({
            'type': 'expiry',
            'code': code,
            'name': r[1],
            'detail': 'الصلاحية الأصلية محتاجة مراجعة: ${r[4]}',
          });
        }
      }
    }
    if (stock != null && expiry != null && catalog != null) {
      for (final entry in totals.entries) {
        if ((entry.value - (batches[entry.key] ?? 0)).abs() > 0.000001) {
          issues.add({
            'type': 'quantity',
            'code': entry.key,
            'name': names[entry.key],
            'stock': entry.value,
            'expiry': batches[entry.key],
            'reason': batches.containsKey(entry.key)
                ? 'quantity_difference'
                : 'missing_expiry_record',
            'negative_stock': entry.value < 0,
            'manual_placeholder':
                entry.key == '1' &&
                clean(names[entry.key] ?? '') == clean('مبيعات غير مكودة'),
            'detail': batches.containsKey(entry.key)
                ? 'فرق كمية بالأجزاء: مخزون ${entry.value} / صلاحية ${batches[entry.key]}'
                : 'الصنف مش موجود في تقرير الصلاحية؛ كميته فيه غير معروفة. رصيد المخزون الأصلي: ${entry.value}'
                    '${entry.value < 0 ? ' — الرصيد سالب ومحتاج مراجعة' : ''}'
                    '${entry.key == '1' && clean(names[entry.key] ?? '') == clean('مبيعات غير مكودة') ? ' — مبيعات غير مكودة؛ راجع الصف قبل اعتباره بضاعة فعلية' : ''}',
          });
        }
      }
    }
    for (final report in reports.where(
      (r) =>
          [LegacyReportKind.sales, LegacyReportKind.purchases].contains(r.kind),
    )) {
      final column = report.kind == LegacyReportKind.sales ? 7 : 1;
      for (var i = 0; i < report.rows.length; i++) {
        final r = report.rows[i], d = DateTime.tryParse(r[column]);
        if (d == null ||
            d.year < 2000 ||
            d.isAfter(date.add(const Duration(days: 1)))) {
          issues.add({
            'type': 'date',
            'code': r[0],
            'name': report.name,
            'row': report.sourceRow(i),
            'detail': 'تاريخ أصلي غير منطقي؛ محفوظ من غير تصحيح: ${r[column]}',
          });
        }
      }
    }
    return issues;
  }
}
