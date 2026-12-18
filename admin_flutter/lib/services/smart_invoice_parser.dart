import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:xml/xml.dart';
import '../data/catalog_search.dart';
import '../data/excel_dates.dart';

enum SmartImportMode { nawakes, vendorInvoice }

enum SourceDocumentKind { spreadsheet, image }

class EgyptianDistributors {
  static const List<({String id, String ar, String en, List<String> tokens})>
  known = [
    (
      id: 'pharma_overseas',
      ar: 'فارما أوفرسيز',
      en: 'Pharma Overseas',
      tokens: [
        'pharma overseas',
        'pharmaoverseas',
        'فارما اوفرسيز',
        'فارما اوفر سيز',
        'فارما أوفرسيز',
        'pho',
      ],
    ),
    (
      id: 'ibn_sina',
      ar: 'ابن سينا فارما',
      en: 'Ibn Sina Pharma',
      tokens: [
        'ibn sina',
        'ibnsina',
        'ابن سينا',
        'إبن سينا',
        'ibn',
      ],
    ),
    (
      id: 'eva_pharma',
      ar: 'إيفا فارما',
      en: 'Eva Pharma',
      tokens: [
        'eva pharma',
        'evapharma',
        'ايفا فارما',
        'إيفا فارما',
        'ايفا فارم',
        'eva',
      ],
    ),
    (
      id: 'united_ucp',
      ar: 'المتحدة للصيادلة (UCP)',
      en: 'United Pharma (UCP)',
      tokens: [
        'united',
        'ucp',
        'المتحدة للصيادلة',
        'المتحده للصيادله',
        'الشركة المتحدة للصيادلة',
        'الشركه المتحده للصيادله',
        'المتحدة',
      ],
    ),
    (
      id: 'multipharma',
      ar: 'مالتي فارما',
      en: 'Multipharma',
      tokens: [
        'multi-pharma',
        'multipharma',
        'multi pharma',
        'مالتى فارما',
        'مالتي فارما',
      ],
    ),
  ];

  static String canonicalize(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return '';
    final norm = searchText(cleaned);
    for (final d in known) {
      for (final tok in d.tokens) {
        final nt = searchText(tok);
        if (norm == nt || (nt.length > 3 && norm.contains(nt))) {
          return '${d.ar} - ${d.en}';
        }
      }
    }
    return cleaned;
  }

  static String? detectInText(String text) {
    final norm = searchText(text);
    if (norm.isEmpty) return null;
    for (final d in known) {
      for (final tok in d.tokens) {
        final nt = searchText(tok);
        if (nt.length <= 3) {
          if (RegExp('(^|\\s)${RegExp.escape(nt)}(\\s|\$)').hasMatch(norm)) {
            return '${d.ar} - ${d.en}';
          }
        } else if (norm.contains(nt)) {
          return '${d.ar} - ${d.en}';
        }
      }
    }
    return null;
  }
}

class FieldConfidence {
  final double itemName;
  final double quantity;
  final double bonus;
  final double publicPrice;
  final double discountPct;
  final double netUnitCost;
  final double batchNumber;
  final double expiry;

  const FieldConfidence({
    this.itemName = 1.0,
    this.quantity = 1.0,
    this.bonus = 1.0,
    this.publicPrice = 1.0,
    this.discountPct = 1.0,
    this.netUnitCost = 1.0,
    this.batchNumber = 1.0,
    this.expiry = 1.0,
  });

  factory FieldConfidence.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const FieldConfidence();
    double read(String k) =>
        ((json[k] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0);
    return FieldConfidence(
      itemName: read('item_name'),
      quantity: read('quantity'),
      bonus: read('bonus'),
      publicPrice: read('public_price'),
      discountPct: read('discount_pct'),
      netUnitCost: read('net_unit_cost'),
      batchNumber: read('batch_number'),
      expiry: read('expiry'),
    );
  }

  bool get hasLowCriticalConfidence =>
      itemName < 0.78 ||
      quantity < 0.80 ||
      publicPrice < 0.78 ||
      netUnitCost < 0.78 ||
      expiry < 0.75;

  double get lowest => [
    itemName,
    quantity,
    bonus,
    publicPrice,
    discountPct,
    netUnitCost,
    batchNumber,
    expiry,
  ].reduce(min);
}

class ExtractedInvoiceRow {
  final int sourceRowNumber;
  final String code;
  final String itemName;
  final double quantity;
  final int bonus;
  final double? publicPrice;
  final double? discountPct;
  final double? netUnitCost;
  final String batchNumber;
  final String expiry;
  final String vendor;
  final FieldConfidence confidence;

  const ExtractedInvoiceRow({
    required this.sourceRowNumber,
    this.code = '',
    required this.itemName,
    required this.quantity,
    this.bonus = 0,
    this.publicPrice,
    this.discountPct,
    this.netUnitCost,
    this.batchNumber = '',
    this.expiry = '',
    this.vendor = '',
    this.confidence = const FieldConfidence(),
  });
}

class ParsedSpreadsheetSheet {
  final String name;
  final List<List<String>> rawRows;
  final int headerRowIndex;
  final Map<String, int> columnMapping;
  final List<ExtractedInvoiceRow> extractedRows;
  final String detectedVendor;
  final String detectedReference;

  const ParsedSpreadsheetSheet({
    required this.name,
    required this.rawRows,
    required this.headerRowIndex,
    required this.columnMapping,
    required this.extractedRows,
    this.detectedVendor = '',
    this.detectedReference = '',
  });
}

class ParsedInvoiceDocument {
  final String fileName;
  final SourceDocumentKind sourceKind;
  final Uint8List rawBytes;
  final List<ParsedSpreadsheetSheet> sheets;
  final int activeSheetIndex;
  final List<ExtractedInvoiceRow> ocrRows;
  final String detectedVendor;
  final String detectedReference;
  final String detectedDate;
  final int suggestedRotationDegrees;

  const ParsedInvoiceDocument({
    required this.fileName,
    required this.sourceKind,
    required this.rawBytes,
    this.sheets = const [],
    this.activeSheetIndex = 0,
    this.ocrRows = const [],
    this.detectedVendor = '',
    this.detectedReference = '',
    this.detectedDate = '',
    this.suggestedRotationDegrees = 0,
  });

  List<ExtractedInvoiceRow> get activeRows =>
      sourceKind == SourceDocumentKind.image
      ? ocrRows
      : (sheets.isEmpty ? const [] : sheets[activeSheetIndex].extractedRows);

  ParsedSpreadsheetSheet? get activeSheet =>
      sheets.isEmpty ? null : sheets[activeSheetIndex];
}

class SmartInvoiceParser {
  static const Map<String, List<String>> columnAliases = {
    'item_name': [
      'اسم الصنف',
      'الصنف',
      'الاسم',
      'اسم الدواء',
      'اسم الصنف التفصيلى',
      'اسم الصنف التفصيلي',
      'بيان الصنف',
      'البيان',
      'item',
      'item name',
      'item_name',
      'product name',
      'product_name',
      'product',
      'description',
      'drug name',
      'medicine',
      'name',
    ],
    'code': [
      'الباركود الدولى',
      'الباركود الدولي',
      'الباركود',
      'باركود',
      'كود الصنف',
      'الكود',
      'كود',
      'barcode',
      'international barcode',
      'ean',
      'sku',
      'item code',
      'item_code',
      'code',
      'id',
    ],
    'quantity': [
      'الكمية',
      'الكميه',
      'المطلوب',
      'الكمية المطلوبة',
      'العبوات',
      'عدد العبوات',
      'العدد',
      'عدد',
      'qty',
      'qnt',
      'quantity',
      'ordered',
      'req',
      'requested',
      'packs',
      'units',
    ],
    'bonus': [
      'البونص',
      'بونص',
      'بونص مجاني',
      'مجاني',
      'مجانى',
      'هدايا',
      'هدية',
      'bonus',
      'free',
      'foc',
      'free qty',
      'gift',
    ],
    'public_price': [
      'سعر الجمهور',
      'جمهور',
      'سعر البيع',
      'السعر للجمهور',
      'السعر',
      'public price',
      'public_price',
      'retail',
      'retail price',
      'sales price',
      'salesprice',
      'sales_price',
      'msrp',
      'price',
    ],
    'discount_pct': [
      'الخصم',
      'نسبة الخصم',
      'خصم الصيدلي',
      'خصم الصيدلى',
      'خصم %',
      'نسبة خصم اخر شراء',
      'خصم أساسي',
      'discount',
      'disc %',
      'disc%',
      'disc',
      'discount %',
      'discount_pct',
    ],
    'net_unit_cost': [
      'سعر الصيدلي',
      'سعر الصيدلى',
      'الصافي',
      'الصافى',
      'صافي الوحدة',
      'تكلفة الوحدة',
      'سعر التكلفة',
      'متوسط التكلفة',
      'net price',
      'net_price',
      'net unit cost',
      'net cost',
      'pharmacist price',
      'unit cost',
      'cost',
      'avg_cost',
    ],
    'batch_number': [
      'التشغيلة',
      'التشغيله',
      'تشغيلة',
      'رقم التشغيلة',
      'لوط',
      'batch',
      'batch no',
      'batch number',
      'batch_number',
      'lot',
      'lot no',
    ],
    'expiry': [
      'الصلاحية',
      'الصلاحيه',
      'تاريخ الصلاحية',
      'الصلاحية الفعلية',
      'تاريخ الانتهاء',
      'انتهاء',
      'expiry',
      'exp',
      'expiry date',
      'exp date',
      'actual_expiry',
      'expiry_date',
    ],
    'batch_and_expiry': [
      'التشغيلة والصلاحية',
      'تشغيلة وصلاحية',
      'batch & expiry',
      'batch/expiry',
      'lot/exp',
    ],
    'vendor': [
      'المورد',
      'اسم المورد',
      'المورد الأساسى',
      'المورد الاساسى',
      'المخزن',
      'الشركة الموزعة',
      'اخر شراء',
      'vendor',
      'supplier',
      'primary vendor',
      'distributor',
    ],
  };

  static final Map<String, List<String>> _normalizedAliases = {
    for (final e in columnAliases.entries)
      e.key: e.value.map(_normHeader).where((s) => s.isNotEmpty).toList(),
  };

  static String _normHeader(String raw) {
    final n = searchText(raw)
        .replaceAll(RegExp(r'[_\-\./\\()\[\]:]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // pandas-style "Unnamed: 6" spacer columns (takreer el nawa2es) are empty.
    return RegExp(r'^unnamed( \d+)?$').hasMatch(n) ? '' : n;
  }

  static String cleanText(String raw) => raw
      .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069\uFEFF]'), '')
      .trim();

  static String normalizeDigits(String raw) => cleanText(raw).replaceAllMapped(
    RegExp('[٠-٩]'),
    (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
  );

  static double? parseNumber(String raw) {
    final s = normalizeDigits(raw)
        .replaceAll(',', '')
        .replaceAll('ج.م', '')
        .replaceAll('egp', '')
        .replaceAll('EGP', '')
        .replaceAll('%', '')
        .trim();
    if (s.isEmpty) return null;
    if (s.contains(':')) {
      final parts = s.split(':');
      final p = double.tryParse(parts[0].trim());
      if (p != null) return p;
    }
    return double.tryParse(s);
  }

  /// Supports shorthand like "10+2" or "10 + 2" -> (qty: 10, bonus: 2)
  static (double? qty, int? inlineBonus) parseQtyAndBonus(String raw) {
    final s = normalizeDigits(raw).replaceAll(',', '').trim();
    if (s.isEmpty) return (null, null);
    final plusMatch = RegExp(
      r'^(\d+(?:\.\d+)?)\s*\+\s*(\d+)$',
    ).firstMatch(s);
    if (plusMatch != null) {
      return (
        double.tryParse(plusMatch.group(1)!),
        int.tryParse(plusMatch.group(2)!),
      );
    }
    return (parseNumber(s), null);
  }

  /// Normalizes expiry strings (MM/YYYY, MM/YY, YYYY/MM, YYYY-MM-DD, Excel dates)
  /// to canonical `MM/YYYY` for grid editing, and converts to `YYYY-MM-DD` (last day of month) on commit.
  static String normalizeExpiryDisplay(String raw) {
    final s = normalizeDigits(raw).trim();
    if (s.isEmpty) return '';
    // YYYY-MM-DD or YYYY/MM/DD
    final iso = RegExp(r'^(\d{4})[/\-\.](\d{1,2})(?:[/\-\.](\d{1,2}))?$')
        .firstMatch(s);
    if (iso != null) {
      final year = int.tryParse(iso.group(1)!) ?? 0;
      final month = int.tryParse(iso.group(2)!) ?? 0;
      if (year >= 2000 && year <= 2100 && month >= 1 && month <= 12) {
        return '${month.toString().padLeft(2, '0')}/$year';
      }
    }
    // MM/YYYY or MM/YY or DD/MM/YYYY
    final dmy = RegExp(r'^(\d{1,2})[/\-\.](\d{1,2})[/\-\.](\d{2,4})$')
        .firstMatch(s);
    if (dmy != null) {
      final month = int.tryParse(dmy.group(2)!) ?? 0;
      var year = int.tryParse(dmy.group(3)!) ?? 0;
      if (year < 100) year += 2000;
      if (year >= 2000 && year <= 2100 && month >= 1 && month <= 12) {
        return '${month.toString().padLeft(2, '0')}/$year';
      }
    }
    final mmyy = RegExp(r'^(\d{1,2})[/\-\.](\d{2,4})$').firstMatch(s);
    if (mmyy != null) {
      var first = int.tryParse(mmyy.group(1)!) ?? 0;
      var second = int.tryParse(mmyy.group(2)!) ?? 0;
      // Handle reversed YY/MM like "28/09" when first > 12 and second <= 12
      if (first > 12 && first <= 50 && second >= 1 && second <= 12) {
        final year = 2000 + first;
        return '${second.toString().padLeft(2, '0')}/$year';
      }
      if (second < 100) second += 2000;
      if (first >= 1 && first <= 12 && second >= 2000 && second <= 2100) {
        return '${first.toString().padLeft(2, '0')}/$second';
      }
    }
    // Excel serial day fallback (e.g. 46750)
    final serial = int.tryParse(s);
    if (serial != null && serial >= 40000 && serial <= 60000) {
      final dt = DateTime.utc(1899, 12, 30).add(Duration(days: serial));
      return '${dt.month.toString().padLeft(2, '0')}/${dt.year}';
    }
    return s;
  }

  /// Converts `MM/YYYY` or `YYYY-MM-DD` to end-of-month ISO `YYYY-MM-DD` for ledger batches.
  static String? expiryToIsoDate(String raw) {
    final s = normalizeDigits(raw).trim();
    if (s.isEmpty) return null;
    final fullIso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
    if (fullIso != null) {
      final dt = DateTime.tryParse(s);
      if (dt != null) return s;
    }
    final norm = normalizeExpiryDisplay(s);
    final mmyyyy = RegExp(r'^(\d{2})/(\d{4})$').firstMatch(norm);
    if (mmyyyy != null) {
      final month = int.parse(mmyyyy.group(1)!);
      final year = int.parse(mmyyyy.group(2)!);
      if (month >= 1 && month <= 12 && year >= 2000 && year <= 2100) {
        final lastDay = DateTime(year, month + 1, 0).day;
        return '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';
      }
    }
    return null;
  }

  /// Parses `.xlsx`, `.xls`, or `.csv` into a [ParsedInvoiceDocument].
  static ParsedInvoiceDocument parseSpreadsheet({
    required String fileName,
    required Uint8List bytes,
  }) {
    if (bytes.isEmpty) {
      throw ArgumentError('الملف اللي رفعته فاضي.');
    }
    if (bytes.length > 25 * 1024 * 1024) {
      throw ArgumentError('الشيت أكبر من 25 ميجا.');
    }
    final lower = fileName.toLowerCase();
    List<(String name, List<List<String>> rows)> rawSheets;

    if (lower.endsWith('.xlsx') || _looksLikeZip(bytes)) {
      rawSheets = _readXlsxSheets(bytes);
    } else if (lower.endsWith('.xls')) {
      rawSheets = _readXlsSheets(bytes);
    } else {
      rawSheets = [('Sheet1', _readDelimitedText(_decodeSmartText(bytes)))];
    }

    final parsedSheets = <ParsedSpreadsheetSheet>[];
    for (final (sheetName, grid) in rawSheets) {
      if (grid.every((r) => r.every((c) => c.trim().isEmpty))) continue;
      parsedSheets.add(_analyzeSheet(sheetName, grid));
    }

    if (parsedSheets.isEmpty) {
      parsedSheets.add(
        const ParsedSpreadsheetSheet(
          name: 'Sheet1',
          rawRows: [],
          headerRowIndex: 0,
          columnMapping: {},
          extractedRows: [],
        ),
      );
    }

    // Pick best sheet: prefer sheets with mapped columns + most extracted rows
    var bestIdx = 0;
    var bestRank = -1;
    for (var i = 0; i < parsedSheets.length; i++) {
      final s = parsedSheets[i];
      final rank =
          s.columnMapping.length * 100 + min<int>(s.extractedRows.length, 99);
      if (s.extractedRows.isNotEmpty && rank > bestRank) {
        bestRank = rank;
        bestIdx = i;
      }
    }

    return ParsedInvoiceDocument(
      fileName: fileName,
      sourceKind: SourceDocumentKind.spreadsheet,
      rawBytes: bytes,
      sheets: parsedSheets,
      activeSheetIndex: bestIdx,
      detectedVendor: parsedSheets[bestIdx].detectedVendor,
      detectedReference: parsedSheets[bestIdx].detectedReference,
    );
  }

  /// Parses pasted tabular text (TSV/CSV from Excel, Google Sheets, or WhatsApp).
  static ParsedInvoiceDocument parseClipboardTable(String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final rows = _readDelimitedText(text);
    final sheet = _analyzeSheet('Clipboard', rows);
    return ParsedInvoiceDocument(
      fileName: 'clipboard-paste.csv',
      sourceKind: SourceDocumentKind.spreadsheet,
      rawBytes: bytes,
      sheets: [sheet],
      activeSheetIndex: 0,
      detectedVendor: sheet.detectedVendor,
      detectedReference: sheet.detectedReference,
    );
  }

  static bool _looksLikeZip(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04;

  static bool _looksLikeOle2(Uint8List bytes) =>
      bytes.length >= 8 &&
      bytes[0] == 0xD0 &&
      bytes[1] == 0xCF &&
      bytes[2] == 0x11 &&
      bytes[3] == 0xE0 &&
      bytes[4] == 0xA1 &&
      bytes[5] == 0xB1 &&
      bytes[6] == 0x1A &&
      bytes[7] == 0xE1;

  /// Auto-detects the real header row (skipping top company banners/metadata)
  /// and extracts structured pharmaceutical rows.
  static ParsedSpreadsheetSheet _analyzeSheet(
    String name,
    List<List<String>> rows,
  ) {
    var bestRow = 0;
    var bestScore = -1;
    var bestMap = <String, int>{};

    final scanLimit = min(rows.length, 45);
    for (var r = 0; r < scanLimit; r++) {
      final (score, mapping) = _scoreCandidateHeaderRow(rows[r]);
      if (score > bestScore) {
        bestScore = score;
        bestRow = r;
        bestMap = mapping;
      }
    }

    // Fallback if headerless 2+ column sheet (e.g. pasted Name + Qty list)
    var dataStartRow = bestRow + 1;
    if (!bestMap.containsKey('item_name') && rows.isNotEmpty) {
      bestRow = 0;
      dataStartRow = 0;
      bestMap = _inferHeaderlessMapping(rows);
    }

    // Scan banner rows above header for distributor name & invoice reference
    var detectedVendor = '';
    var detectedReference = '';
    for (var r = 0; r < bestRow; r++) {
      final line = rows[r].where((c) => c.trim().isNotEmpty).join(' ');
      if (detectedVendor.isEmpty) {
        final v = EgyptianDistributors.detectInText(line);
        if (v != null) detectedVendor = v;
      }
      if (detectedReference.isEmpty) {
        final refMatch = RegExp(
          r'(?:رقم الفاتورة|فاتورة رقم|invoice\s*(?:no|#|number)?)\s*[:\-]?\s*([A-Za-z0-9\-/]{3,24})',
          caseSensitive: false,
        ).firstMatch(normalizeDigits(line));
        if (refMatch != null) {
          detectedReference = refMatch.group(1)!.trim();
        }
      }
    }

    final extracted = <ExtractedInvoiceRow>[];
    final vendorCounts = <String, int>{};

    for (var r = dataStartRow; r < rows.length; r++) {
      final row = rows[r];
      if (row.every((c) => cleanText(c).isEmpty)) continue;

      String cell(String field) {
        final idx = bestMap[field];
        if (idx == null || idx < 0 || idx >= row.length) return '';
        return cleanText(row[idx]);
      }

      final itemName = cell('item_name');
      if (itemName.isEmpty) continue;
      if (_isSummaryOrBannerRow(itemName)) continue;

      final code = normalizeDigits(cell('code'));
      final (parsedQty, inlineBonus) = parseQtyAndBonus(cell('quantity'));
      final explicitBonus = parseNumber(cell('bonus'))?.round();
      final bonus = max(0, explicitBonus ?? inlineBonus ?? 0);
      final qty = parsedQty ?? 1.0;
      if (qty <= 0 && bonus <= 0) continue;

      final publicPrice = parseNumber(cell('public_price'));
      var discountPct = parseNumber(cell('discount_pct'));
      if (discountPct != null && discountPct > 0 && discountPct < 1.0) {
        // Handle fractional percentage e.g. 0.25 -> 25%
        discountPct = double.parse((discountPct * 100).toStringAsFixed(2));
      }
      final netUnitCost = parseNumber(cell('net_unit_cost'));

      var batch = cell('batch_number');
      var expiry = normalizeExpiryDisplay(cell('expiry'));
      final combinedBatchExp = cell('batch_and_expiry');
      if (combinedBatchExp.isNotEmpty && (batch.isEmpty || expiry.isEmpty)) {
        final parts = combinedBatchExp.split(RegExp(r'[\s\-\|/]+'));
        for (final p in parts) {
          final maybeExp = normalizeExpiryDisplay(p);
          if (expiry.isEmpty && RegExp(r'^\d{2}/\d{4}$').hasMatch(maybeExp)) {
            expiry = maybeExp;
          } else if (batch.isEmpty && p.trim().isNotEmpty) {
            batch = p.trim();
          }
        }
      }

      final rawVendor = cell('vendor');
      final canonVendor = EgyptianDistributors.canonicalize(rawVendor);
      if (canonVendor.isNotEmpty) {
        vendorCounts[canonVendor] = (vendorCounts[canonVendor] ?? 0) + 1;
      }

      extracted.add(
        ExtractedInvoiceRow(
          sourceRowNumber: r + 1,
          code: code,
          itemName: itemName,
          quantity: qty,
          bonus: bonus,
          publicPrice: publicPrice != null && publicPrice > 0
              ? publicPrice
              : null,
          discountPct: discountPct != null && discountPct >= 0
              ? discountPct
              : null,
          netUnitCost: netUnitCost != null && netUnitCost > 0
              ? netUnitCost
              : null,
          batchNumber: batch,
          expiry: expiry,
          vendor: canonVendor,
        ),
      );
    }

    if (detectedVendor.isEmpty && vendorCounts.isNotEmpty) {
      final top = vendorCounts.entries.reduce(
        (a, b) => a.value >= b.value ? a : b,
      );
      detectedVendor = top.key;
    }

    return ParsedSpreadsheetSheet(
      name: name,
      rawRows: rows,
      headerRowIndex: bestRow,
      columnMapping: bestMap,
      extractedRows: extracted,
      detectedVendor: detectedVendor,
      detectedReference: detectedReference,
    );
  }

  static bool _isSummaryOrBannerRow(String itemName) {
    final norm = _normHeader(itemName);
    if (norm.isEmpty) return true;
    const summaryTokens = [
      'الاجمالى',
      'الاجمالي',
      'المجموع',
      'اجمالى الفاتورة',
      'اجمالي الفاتورة',
      'صافى الفاتورة',
      'صافي الفاتورة',
      'total',
      'grand total',
      'subtotal',
      'sub total',
      'net total',
    ];
    return summaryTokens.any((t) => norm == _normHeader(t));
  }

  static (int score, Map<String, int> mapping) _scoreCandidateHeaderRow(
    List<String> row,
  ) {
    final mapping = <String, int>{};
    final usedCols = <int>{};
    var score = 0;

    // Pass 1: exact normalized header match
    for (final entry in _normalizedAliases.entries) {
      for (var c = 0; c < row.length; c++) {
        if (usedCols.contains(c)) continue;
        final cellNorm = _normHeader(row[c]);
        if (cellNorm.isEmpty || cellNorm.length > 45) continue;
        if (entry.value.contains(cellNorm)) {
          mapping[entry.key] = c;
          usedCols.add(c);
          score += entry.key == 'item_name' ? 12 : 6;
          break;
        }
      }
    }

    // Pass 2: substring match for headers with extra annotations like "سعر الجمهور (ج.م)"
    for (final entry in _normalizedAliases.entries) {
      if (mapping.containsKey(entry.key)) continue;
      for (var c = 0; c < row.length; c++) {
        if (usedCols.contains(c)) continue;
        final cellNorm = _normHeader(row[c]);
        if (cellNorm.isEmpty || cellNorm.length > 50) continue;
        if (entry.value.any(
          (alias) => alias.length >= 4 && cellNorm.contains(alias),
        )) {
          mapping[entry.key] = c;
          usedCols.add(c);
          score += entry.key == 'item_name' ? 9 : 4;
          break;
        }
      }
    }

    if (!mapping.containsKey('item_name')) {
      score -= 10;
    }
    return (score, mapping);
  }

  static Map<String, int> _inferHeaderlessMapping(List<List<String>> rows) {
    final sample = rows.firstWhere(
      (r) => r.any((c) => cleanText(c).isNotEmpty),
      orElse: () => const [],
    );
    var textCol = -1;
    var numCol = -1;
    for (var c = 0; c < sample.length; c++) {
      final v = cleanText(sample[c]);
      if (v.isEmpty) continue;
      if (parseNumber(v) == null && textCol < 0) {
        textCol = c;
      } else if (parseNumber(v) != null && textCol >= 0 && numCol < 0) {
        numCol = c;
      }
    }
    if (textCol < 0 || numCol < 0) return const {};
    return {
      'item_name': textCol,
      'quantity': numCol,
    };
  }

  // ---------------------------------------------------------------------------
  // Multi-sheet .xlsx reader
  // ---------------------------------------------------------------------------
  static List<(String, List<List<String>>)> _readXlsxSheets(Uint8List bytes) {
    final view = ByteData.sublistView(bytes);
    var inflated = 0;
    for (var i = 0; i + 46 < bytes.length; i++) {
      if (view.getUint32(i, Endian.little) == 0x02014b50) {
        final size = view.getUint32(i + 24, Endian.little);
        inflated += size;
        if (size > 48 * 1024 * 1024 || inflated > 120 * 1024 * 1024) {
          throw ArgumentError('الشيت أكبر من الحد الآمن.');
        }
      }
    }

    final archive = ZipDecoder().decodeBytes(bytes);
    String content(String path) {
      final normalized = path.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
      final entry =
          archive.findFile(normalized) ??
          archive.files.where((f) => f.name.toLowerCase() == normalized.toLowerCase()).firstOrNull;
      if (entry == null) return '';
      return utf8.decode(entry.content as List<int>, allowMalformed: true);
    }

    final sharedXml = content('xl/sharedStrings.xml');
    final shared = sharedXml.isEmpty
        ? const <String>[]
        : XmlDocument.parse(sharedXml)
              .findAllElements('si')
              .map((si) => si.findAllElements('t').map((t) => t.innerText).join())
              .toList();

    final workbookXml = content('xl/workbook.xml');
    final stylesXml = content('xl/styles.xml');
    final dates = ExcelDates(stylesXml, workbookXml);

    final relsXml = content('xl/_rels/workbook.xml.rels');
    final relTargets = <String, String>{};
    if (relsXml.isNotEmpty) {
      for (final rel in XmlDocument.parse(relsXml).findAllElements('Relationship')) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) {
          relTargets[id] = target.startsWith('/')
              ? target.substring(1)
              : (target.startsWith('xl/') ? target : 'xl/$target');
        }
      }
    }

    final sheetEntries = <(String name, String path)>[];
    if (workbookXml.isNotEmpty) {
      var idx = 1;
      for (final s in XmlDocument.parse(workbookXml).findAllElements('sheet')) {
        final name = s.getAttribute('name') ?? 'Sheet$idx';
        final rId =
            s.getAttribute('r:id') ??
            s.attributes
                .where((a) => a.name.local == 'id')
                .map((a) => a.value)
                .firstOrNull;
        final path = (rId != null ? relTargets[rId] : null) ??
            'xl/worksheets/sheet$idx.xml';
        sheetEntries.add((name, path));
        idx++;
      }
    }
    if (sheetEntries.isEmpty) {
      sheetEntries.add(('Sheet1', 'xl/worksheets/sheet1.xml'));
    }

    final results = <(String, List<List<String>>)>[];
    for (final (sheetName, sheetPath) in sheetEntries) {
      final xmlText = content(sheetPath);
      if (xmlText.isEmpty) continue;
      final grid = _parseXlsxWorksheetXml(xmlText, shared, dates);
      results.add((sheetName, grid));
    }
    return results;
  }

  static List<List<String>> _parseXlsxWorksheetXml(
    String xmlText,
    List<String> shared,
    ExcelDates dates,
  ) {
    final doc = XmlDocument.parse(xmlText);
    final rows = <List<String>>[];
    for (final rowEl in doc.findAllElements('row')) {
      final cells = <int, String>{};
      var maxCol = -1;
      var nextSequentialCol = 0;
      for (final c in rowEl.findElements('c')) {
        final ref = c.getAttribute('r') ?? '';
        final col = ref.isEmpty ? nextSequentialCol : _xlsxColumnIndex(ref);
        nextSequentialCol = col + 1;
        if (col > maxCol) maxCol = col;

        final type = c.getAttribute('t');
        final style = int.tryParse(c.getAttribute('s') ?? '');
        final rawVal = c.getElement('v')?.innerText ?? '';
        String resolved;
        if (type == 's') {
          final sIdx = int.tryParse(rawVal) ?? -1;
          resolved = (sIdx >= 0 && sIdx < shared.length) ? shared[sIdx] : '';
        } else if (type == 'inlineStr') {
          resolved = c.findAllElements('t').map((t) => t.innerText).join();
        } else if ((type == null || type == 'n') && style != null) {
          resolved = dates.decode(rawVal, style) ?? rawVal;
        } else {
          resolved = rawVal;
        }
        cells[col] = resolved.trim();
      }
      if (maxCol >= 0) {
        rows.add(List.generate(maxCol + 1, (i) => cells[i] ?? ''));
      }
    }
    return rows;
  }

  static int _xlsxColumnIndex(String cellRef) {
    final letters = cellRef.replaceAll(RegExp(r'[^A-Za-z]'), '').toUpperCase();
    if (letters.isEmpty) return 0;
    return letters.codeUnits.fold(0, (n, u) => n * 26 + u - 64) - 1;
  }

  // ---------------------------------------------------------------------------
  // .xls reader: supports OLE2 Compound Binary BIFF8, SpreadsheetML 2003 XML,
  // HTML Table exports (common in Egyptian distributor web portals), and TSV/CSV.
  // ---------------------------------------------------------------------------
  static List<(String, List<List<String>>)> _readXlsSheets(Uint8List bytes) {
    if (_looksLikeOle2(bytes)) {
      final biffSheets = _Biff8XlsReader.read(bytes);
      if (biffSheets.isNotEmpty) return biffSheets;
    }
    final text = _decodeSmartText(bytes);
    final trimmed = text.trimLeft();
    if (trimmed.startsWith('<?xml') || trimmed.contains('<Worksheet')) {
      final xmlSheets = _parseSpreadsheetMl2003(text);
      if (xmlSheets.isNotEmpty) return xmlSheets;
    }
    if (RegExp(r'<table[\s>]', caseSensitive: false).hasMatch(text)) {
      final htmlRows = _parseHtmlTable(text);
      if (htmlRows.isNotEmpty) return [('Sheet1', htmlRows)];
    }
    return [('Sheet1', _readDelimitedText(text))];
  }

  static List<(String, List<List<String>>)> _parseSpreadsheetMl2003(
    String xmlText,
  ) {
    try {
      final doc = XmlDocument.parse(xmlText);
      final sheets = <(String, List<List<String>>)>[];
      var idx = 1;
      for (final ws in doc.findAllElements('Worksheet')) {
        final name =
            ws.attributes
                .where((a) => a.name.local == 'Name')
                .map((a) => a.value)
                .firstOrNull ??
            'Sheet$idx';
        final rows = <List<String>>[];
        for (final rowEl in ws.findAllElements('Row')) {
          final row = <String>[];
          for (final cellEl in rowEl.findElements('Cell')) {
            final idxAttr = cellEl.attributes
                .where((a) => a.name.local == 'Index')
                .map((a) => int.tryParse(a.value))
                .firstOrNull;
            if (idxAttr != null && idxAttr > 1) {
              while (row.length < idxAttr - 1) {
                row.add('');
              }
            }
            final data = cellEl.findAllElements('Data').map((d) => d.innerText).join();
            row.add(cleanText(data));
          }
          if (row.any((c) => c.isNotEmpty)) rows.add(row);
        }
        sheets.add((name, rows));
        idx++;
      }
      return sheets;
    } catch (_) {
      return const [];
    }
  }

  static List<List<String>> _parseHtmlTable(String html) {
    final rows = <List<String>>[];
    final trMatches = RegExp(
      r'<tr[^>]*>([\s\S]*?)</tr>',
      caseSensitive: false,
    ).allMatches(html);
    for (final tr in trMatches) {
      final cells = <String>[];
      final tdMatches = RegExp(
        r'<t[dh][^>]*>([\s\S]*?)</t[dh]>',
        caseSensitive: false,
      ).allMatches(tr.group(1)!);
      for (final td in tdMatches) {
        final stripped = td
            .group(1)!
            .replaceAll(RegExp(r'<[^>]+>'), ' ')
            .replaceAll('&nbsp;', ' ')
            .replaceAll('&amp;', '&')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        cells.add(cleanText(stripped));
      }
      if (cells.any((c) => c.isNotEmpty)) rows.add(cells);
    }
    return rows;
  }

  static List<List<String>> _readDelimitedText(String rawText) {
    final text = rawText.replaceFirst('\uFEFF', '');
    final firstNonEmpty = text
        .split(RegExp(r'\r?\n'))
        .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
    final tabCount = '\t'.allMatches(firstNonEmpty).length;
    final semiCount = ';'.allMatches(firstNonEmpty).length;
    final commaCount = ','.allMatches(firstNonEmpty).length;
    final delimiter = tabCount > max(semiCount, commaCount)
        ? '\t'
        : (semiCount > commaCount ? ';' : ',');

    return CsvToListConverter(
          shouldParseNumbers: false,
          fieldDelimiter: delimiter,
          eol: text.contains('\r\n') ? '\r\n' : '\n',
        )
        .convert(text)
        .map((r) => r.map((v) => cleanText(v.toString())).toList())
        .toList();
  }

  /// Decodes UTF-8, UTF-16LE/BE, or Windows-1256 (Arabic ANSI CP1256).
  static String _decodeSmartText(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add(bytes[i] | (bytes[i + 1] << 8));
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return _decodeWindows1256(bytes);
    }
  }

  static const Map<int, int> _cp1256Overrides = {
    0x81: 0x067E,
    0x8A: 0x0679,
    0x8D: 0x0686,
    0x8E: 0x0698,
    0x8F: 0x0688,
    0x90: 0x06AF,
    0x98: 0x06A9,
    0x9A: 0x0691,
    0x9F: 0x06BA,
    0xA1: 0x060C,
    0xAA: 0x06BE,
    0xBA: 0x061B,
    0xBF: 0x061F,
    0xC0: 0x06C1,
    0xC1: 0x0621,
    0xC2: 0x0622,
    0xC3: 0x0623,
    0xC4: 0x0624,
    0xC5: 0x0625,
    0xC6: 0x0626,
    0xC7: 0x0627,
    0xC8: 0x0628,
    0xC9: 0x0629,
    0xCA: 0x062A,
    0xCB: 0x062B,
    0xCC: 0x062C,
    0xCD: 0x062D,
    0xCE: 0x062E,
    0xCF: 0x062F,
    0xD0: 0x0630,
    0xD1: 0x0631,
    0xD2: 0x0632,
    0xD3: 0x0633,
    0xD4: 0x0634,
    0xD5: 0x0635,
    0xD6: 0x0636,
    0xD8: 0x0637,
    0xD9: 0x0638,
    0xDA: 0x0639,
    0xDB: 0x063A,
    0xDC: 0x0640,
    0xDD: 0x0641,
    0xDE: 0x0642,
    0xDF: 0x0643,
    0xE1: 0x0644,
    0xE3: 0x0645,
    0xE4: 0x0646,
    0xE5: 0x0647,
    0xE6: 0x0648,
    0xEC: 0x0649,
    0xED: 0x064A,
    0xF0: 0x064B,
    0xF1: 0x064C,
    0xF2: 0x064D,
    0xF3: 0x064E,
    0xF5: 0x064F,
    0xF6: 0x0650,
    0xF8: 0x0651,
    0xFA: 0x0652,
  };

  static String _decodeWindows1256(Uint8List bytes) =>
      String.fromCharCodes(bytes.map((b) => _cp1256Overrides[b] ?? b));
}

// -----------------------------------------------------------------------------
// Pure-Dart OLE2 Compound Document + BIFF8 (.xls) Workbook Stream Reader
// -----------------------------------------------------------------------------
class _Biff8XlsReader {
  static const int _freeSect = -1;
  static const int _endOfChain = -2;

  static List<(String, List<List<String>>)> read(Uint8List bytes) {
    try {
      final workbookBytes = _extractWorkbookStream(bytes);
      if (workbookBytes == null || workbookBytes.isEmpty) return const [];
      return _parseBiff8Workbook(workbookBytes);
    } catch (_) {
      return const [];
    }
  }

  static Uint8List? _extractWorkbookStream(Uint8List bytes) {
    if (bytes.length < 512) return null;
    final view = ByteData.sublistView(bytes);
    final sectorShift = view.getUint16(30, Endian.little);
    final miniShift = view.getUint16(32, Endian.little);
    final sectorSize = 1 << sectorShift;
    final miniSectorSize = 1 << miniShift;

    final numFatSectors = view.getInt32(44, Endian.little);
    final firstDirSector = view.getInt32(48, Endian.little);
    final miniCutoff = view.getUint32(56, Endian.little);
    final firstMiniFatSector = view.getInt32(60, Endian.little);
    final numMiniFatSectors = view.getInt32(64, Endian.little);
    var difatSector = view.getInt32(68, Endian.little);
    final numDifatSectors = view.getInt32(72, Endian.little);

    int sectorOffset(int secId) => 512 + secId * sectorSize;

    final fatSectorIds = <int>[];
    for (var i = 0; i < 109 && fatSectorIds.length < numFatSectors; i++) {
      final sid = view.getInt32(76 + i * 4, Endian.little);
      if (sid >= 0) fatSectorIds.add(sid);
    }
    var difatVisited = 0;
    while (difatSector >= 0 &&
        difatVisited < numDifatSectors &&
        fatSectorIds.length < numFatSectors) {
      difatVisited++;
      final base = sectorOffset(difatSector);
      if (base + sectorSize > bytes.length) break;
      final entriesPerDifat = (sectorSize ~/ 4) - 1;
      for (var i = 0;
          i < entriesPerDifat && fatSectorIds.length < numFatSectors;
          i++) {
        final sid = view.getInt32(base + i * 4, Endian.little);
        if (sid >= 0) fatSectorIds.add(sid);
      }
      difatSector = view.getInt32(base + sectorSize - 4, Endian.little);
    }

    final fat = <int>[];
    for (final sid in fatSectorIds) {
      final base = sectorOffset(sid);
      if (base < 0 || base + sectorSize > bytes.length) continue;
      for (var i = 0; i < sectorSize; i += 4) {
        fat.add(view.getInt32(base + i, Endian.little));
      }
    }

    Uint8List readChain(int startSector, {int? exactSize}) {
      final out = BytesBuilder(copy: false);
      var sec = startSector;
      var guard = 0;
      while (sec >= 0 && sec != _endOfChain && sec != _freeSect && guard < 200000) {
        guard++;
        final off = sectorOffset(sec);
        if (off < 0 || off + sectorSize > bytes.length) break;
        out.add(Uint8List.sublistView(bytes, off, off + sectorSize));
        if (exactSize != null && out.length >= exactSize) break;
        sec = sec < fat.length ? fat[sec] : _endOfChain;
      }
      final built = out.takeBytes();
      if (exactSize != null && built.length > exactSize) {
        return Uint8List.sublistView(built, 0, exactSize);
      }
      return built;
    }

    final dirBytes = readChain(firstDirSector);
    final dirView = ByteData.sublistView(dirBytes);

    int? rootStartSector;
    int? rootSize;
    int? wbStartSector;
    int? wbSize;

    for (var off = 0; off + 128 <= dirBytes.length; off += 128) {
      final nameByteLen = dirView.getUint16(off + 64, Endian.little);
      final objType = dirBytes[off + 66];
      if (objType == 0 || nameByteLen < 2 || nameByteLen > 64) continue;
      final chars = <int>[];
      for (var i = 0; i + 1 < nameByteLen - 2; i += 2) {
        chars.add(dirView.getUint16(off + i, Endian.little));
      }
      final name = String.fromCharCodes(chars).toLowerCase();
      final startSec = dirView.getInt32(off + 116, Endian.little);
      final streamSize = dirView.getUint32(off + 120, Endian.little);

      if (objType == 5) {
        rootStartSector = startSec;
        rootSize = streamSize;
      } else if (objType == 2 && (name == 'workbook' || name == 'book')) {
        wbStartSector = startSec;
        wbSize = streamSize;
      }
    }

    if (wbStartSector == null || wbSize == null) return null;
    if (wbSize >= miniCutoff || rootStartSector == null || numMiniFatSectors <= 0) {
      return readChain(wbStartSector, exactSize: wbSize);
    }

    // Read from MiniStream
    final miniFatBytes = readChain(firstMiniFatSector);
    final miniFatView = ByteData.sublistView(miniFatBytes);
    final miniFat = <int>[
      for (var i = 0; i + 4 <= miniFatBytes.length; i += 4)
        miniFatView.getInt32(i, Endian.little),
    ];
    final miniStream = readChain(rootStartSector, exactSize: rootSize);
    final out = BytesBuilder(copy: false);
    var msec = wbStartSector;
    var guard = 0;
    while (msec >= 0 && msec != _endOfChain && guard < 200000) {
      guard++;
      final off = msec * miniSectorSize;
      if (off < 0 || off + miniSectorSize > miniStream.length) break;
      out.add(Uint8List.sublistView(miniStream, off, off + miniSectorSize));
      if (out.length >= wbSize) break;
      msec = msec < miniFat.length ? miniFat[msec] : _endOfChain;
    }
    final built = out.takeBytes();
    return built.length > wbSize
        ? Uint8List.sublistView(built, 0, wbSize)
        : built;
  }

  static List<(String, List<List<String>>)> _parseBiff8Workbook(
    Uint8List data,
  ) {
    final view = ByteData.sublistView(data);
    final sst = <String>[];
    final boundSheets = <(String name, int offset)>[];

    // First pass in Workbook Globals: collect BOUNDSHEET and SST (+ CONTINUEs)
    var pos = 0;
    while (pos + 4 <= data.length) {
      final recId = view.getUint16(pos, Endian.little);
      final recLen = view.getUint16(pos + 2, Endian.little);
      final bodyStart = pos + 4;
      if (bodyStart + recLen > data.length) break;

      if (recId == 0x0085 && recLen >= 8) {
        // BOUNDSHEET
        final sheetOffset = view.getUint32(bodyStart, Endian.little);
        final grbit = data[bodyStart + 4]; // 0 = visible
        final dt = data[bodyStart + 5]; // 0 = worksheet
        if (dt == 0 && grbit != 2) {
          final cch = data[bodyStart + 6];
          final flags = data[bodyStart + 7];
          final (sheetName, _) = _readShortUnicode(
            data,
            bodyStart + 8,
            cch,
            flags,
          );
          boundSheets.add((sheetName, sheetOffset));
        }
      } else if (recId == 0x00FC) {
        // SST (may be followed by 0x003C CONTINUE records)
        final chunks = <Uint8List>[
          Uint8List.sublistView(data, bodyStart, bodyStart + recLen),
        ];
        var nextPos = bodyStart + recLen;
        while (nextPos + 4 <= data.length) {
          final nId = view.getUint16(nextPos, Endian.little);
          final nLen = view.getUint16(nextPos + 2, Endian.little);
          if (nId != 0x003C || nextPos + 4 + nLen > data.length) break;
          chunks.add(
            Uint8List.sublistView(data, nextPos + 4, nextPos + 4 + nLen),
          );
          nextPos += 4 + nLen;
        }
        sst.addAll(_parseSstChunks(chunks));
        pos = nextPos;
        continue;
      } else if (recId == 0x000A) {
        // EOF of Workbook Globals
        break;
      }
      pos = bodyStart + recLen;
    }

    final results = <(String, List<List<String>>)>[];
    for (final (sheetName, sheetOffset) in boundSheets) {
      if (sheetOffset < 0 || sheetOffset + 4 > data.length) continue;
      final grid = _parseBiff8Sheet(data, sheetOffset, sst);
      results.add((sheetName, grid));
    }
    return results;
  }

  static List<String> _parseSstChunks(List<Uint8List> chunks) {
    if (chunks.isEmpty || chunks[0].length < 8) return const [];
    final firstView = ByteData.sublistView(chunks[0]);
    final uniqueCount = firstView.getUint32(4, Endian.little);

    var chunkIdx = 0;
    var offset = 8;

    bool ensureBytes(int needed) {
      while (chunkIdx < chunks.length && offset >= chunks[chunkIdx].length) {
        chunkIdx++;
        offset = 0;
      }
      return chunkIdx < chunks.length &&
          offset + needed <= chunks[chunkIdx].length;
    }

    int readU8() {
      ensureBytes(1);
      return chunks[chunkIdx][offset++];
    }

    int readU16() {
      final b0 = readU8();
      final b1 = readU8();
      return b0 | (b1 << 8);
    }

    int readU32() {
      final b0 = readU16();
      final b1 = readU16();
      return b0 | (b1 << 16);
    }

    void skipBytes(int count) {
      var rem = count;
      while (rem > 0 && chunkIdx < chunks.length) {
        final avail = chunks[chunkIdx].length - offset;
        if (avail <= 0) {
          chunkIdx++;
          offset = 0;
          continue;
        }
        final step = min(rem, avail);
        offset += step;
        rem -= step;
      }
    }

    final out = <String>[];
    for (var s = 0; s < uniqueCount && chunkIdx < chunks.length; s++) {
      if (!ensureBytes(3)) break;
      final cch = readU16();
      final flags = readU8();
      var isUtf16 = (flags & 0x01) != 0;
      final hasExt = (flags & 0x04) != 0;
      final hasRich = (flags & 0x08) != 0;
      final richRuns = hasRich ? readU16() : 0;
      final extSize = hasExt ? readU32() : 0;

      final codeUnits = <int>[];
      var charsLeft = cch;
      while (charsLeft > 0 && chunkIdx < chunks.length) {
        var avail = chunks[chunkIdx].length - offset;
        if (avail <= 0) {
          chunkIdx++;
          if (chunkIdx >= chunks.length || chunks[chunkIdx].isEmpty) break;
          // First byte of a CONTINUE inside character array specifies new fHighByte
          isUtf16 = (chunks[chunkIdx][0] & 0x01) != 0;
          offset = 1;
          avail = chunks[chunkIdx].length - offset;
        }
        if (isUtf16) {
          final take = min(charsLeft, avail ~/ 2);
          if (take <= 0) break;
          final cData = chunks[chunkIdx];
          for (var i = 0; i < take; i++) {
            codeUnits.add(cData[offset] | (cData[offset + 1] << 8));
            offset += 2;
          }
          charsLeft -= take;
        } else {
          final take = min(charsLeft, avail);
          if (take <= 0) break;
          final cData = chunks[chunkIdx];
          for (var i = 0; i < take; i++) {
            codeUnits.add(cData[offset++]);
          }
          charsLeft -= take;
        }
      }
      if (richRuns > 0) skipBytes(richRuns * 4);
      if (extSize > 0) skipBytes(extSize);
      out.add(String.fromCharCodes(codeUnits).trim());
    }
    return out;
  }

  static List<List<String>> _parseBiff8Sheet(
    Uint8List data,
    int startOffset,
    List<String> sst,
  ) {
    final view = ByteData.sublistView(data);
    final grid = <int, Map<int, String>>{};
    var maxRow = -1;
    final maxColPerRow = <int, int>{};

    void setCell(int r, int c, String val) {
      final cleaned = val.trim();
      if (cleaned.isEmpty) return;
      if (r > maxRow) maxRow = r;
      final prevMax = maxColPerRow[r] ?? -1;
      if (c > prevMax) maxColPerRow[r] = c;
      (grid[r] ??= <int, String>{})[c] = cleaned;
    }

    var pos = startOffset;
    var depth = 0;
    int? pendingFormulaRow;
    int? pendingFormulaCol;

    while (pos + 4 <= data.length) {
      final recId = view.getUint16(pos, Endian.little);
      final recLen = view.getUint16(pos + 2, Endian.little);
      final b = pos + 4;
      if (b + recLen > data.length) break;

      if (recId == 0x0809) {
        depth++;
      } else if (recId == 0x000A) {
        depth--;
        if (depth <= 0) break;
      } else if (depth == 1) {
        if (recId == 0x00FD && recLen >= 10) {
          // LABELSST
          final row = view.getUint16(b, Endian.little);
          final col = view.getUint16(b + 2, Endian.little);
          final sstIdx = view.getUint32(b + 6, Endian.little);
          if (sstIdx >= 0 && sstIdx < sst.length) {
            setCell(row, col, sst[sstIdx]);
          }
        } else if (recId == 0x0204 && recLen >= 8) {
          // LABEL
          final row = view.getUint16(b, Endian.little);
          final col = view.getUint16(b + 2, Endian.little);
          final cch = view.getUint16(b + 6, Endian.little);
          if (b + 9 <= b + recLen) {
            final flags = data[b + 8];
            final (txt, _) = _readShortUnicode(data, b + 9, cch, flags);
            setCell(row, col, txt);
          }
        } else if (recId == 0x0203 && recLen >= 14) {
          // NUMBER (IEEE 754 float64)
          final row = view.getUint16(b, Endian.little);
          final col = view.getUint16(b + 2, Endian.little);
          final numVal = view.getFloat64(b + 6, Endian.little);
          setCell(row, col, _fmtNum(numVal));
        } else if (recId == 0x027E && recLen >= 10) {
          // RK
          final row = view.getUint16(b, Endian.little);
          final col = view.getUint16(b + 2, Endian.little);
          final rk = view.getInt32(b + 6, Endian.little);
          setCell(row, col, _fmtNum(_decodeRk(rk)));
        } else if (recId == 0x00BD && recLen >= 6) {
          // MULRK
          final row = view.getUint16(b, Endian.little);
          final colFirst = view.getUint16(b + 2, Endian.little);
          final colLast = view.getUint16(b + recLen - 2, Endian.little);
          var off = b + 4;
          for (var c = colFirst; c <= colLast && off + 6 <= b + recLen - 2; c++) {
            final rk = view.getInt32(off + 2, Endian.little);
            setCell(row, c, _fmtNum(_decodeRk(rk)));
            off += 6;
          }
        } else if (recId == 0x0006 && recLen >= 14) {
          // FORMULA
          final row = view.getUint16(b, Endian.little);
          final col = view.getUint16(b + 2, Endian.little);
          if (data[b + 12] == 0xFF && data[b + 13] == 0xFF) {
            if (data[b + 6] == 0) {
              pendingFormulaRow = row;
              pendingFormulaCol = col;
            }
          } else {
            final numVal = view.getFloat64(b + 6, Endian.little);
            setCell(row, col, _fmtNum(numVal));
          }
        } else if (recId == 0x0207 &&
            pendingFormulaRow != null &&
            pendingFormulaCol != null &&
            recLen >= 3) {
          // STRING cached result of previous FORMULA
          final cch = view.getUint16(b, Endian.little);
          final flags = data[b + 2];
          final (txt, _) = _readShortUnicode(data, b + 3, cch, flags);
          setCell(pendingFormulaRow, pendingFormulaCol, txt);
          pendingFormulaRow = null;
          pendingFormulaCol = null;
        }
      }
      pos = b + recLen;
    }

    if (maxRow < 0) return const [];
    final rows = <List<String>>[];
    for (var r = 0; r <= min(maxRow, 20000); r++) {
      final rowMap = grid[r];
      if (rowMap == null || rowMap.isEmpty) {
        rows.add(const []);
        continue;
      }
      final maxC = min(maxColPerRow[r] ?? 0, 200);
      rows.add(List.generate(maxC + 1, (c) => rowMap[c] ?? ''));
    }
    return rows;
  }

  static double _decodeRk(int rk) {
    double val;
    if ((rk & 0x02) != 0) {
      val = (rk >> 2).toDouble();
    } else {
      final bd = ByteData(8);
      bd.setInt32(0, 0, Endian.little);
      bd.setInt32(4, rk & ~0x03, Endian.little);
      val = bd.getFloat64(0, Endian.little);
    }
    if ((rk & 0x01) != 0) val /= 100.0;
    return val;
  }

  static String _fmtNum(double v) {
    if (!v.isFinite) return '';
    if ((v - v.roundToDouble()).abs() < 1e-9) {
      return v.round().toString();
    }
    return v
        .toStringAsFixed(4)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  static (String, int) _readShortUnicode(
    Uint8List data,
    int offset,
    int cch,
    int flags,
  ) {
    final isUtf16 = (flags & 0x01) != 0;
    final units = <int>[];
    var pos = offset;
    for (var i = 0; i < cch; i++) {
      if (isUtf16) {
        if (pos + 2 > data.length) break;
        units.add(data[pos] | (data[pos + 1] << 8));
        pos += 2;
      } else {
        if (pos + 1 > data.length) break;
        units.add(data[pos++]);
      }
    }
    return (String.fromCharCodes(units).trim(), pos);
  }
}
