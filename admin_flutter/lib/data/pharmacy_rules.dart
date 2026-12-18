// Pure pharmacy business rules shared by the importer, POS, reports and tests.
// No Flutter imports: everything here is unit-testable and cheap to call.

/// Rejects corrupted numeric/symbol-only names (e.g. "12", "35", "---")
/// while keeping real names that combine numbers and letters ("1,2,3 EXTRA", "555 COLOGNE").
bool isValidProductName(String? raw) {
  final cleaned = (raw ?? '')
      .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '')
      .trim();
  if (cleaned.isEmpty) return false;
  return RegExp(r'[A-Za-z\u0621-\u064A\u0671-\u06D3]').hasMatch(cleaned);
}

/// Result of reading an expiry value from a supplier/PharmaFly sheet.
class ParsedExpiry {
  /// ISO calendar date (YYYY-MM-DD) or null when the value is missing or
  /// could not be read. Null never means "expired".
  final String? iso;

  /// Short label shown to staff, e.g. `2027/03`.
  final String display;
  const ParsedExpiry(this.iso, this.display);
  bool get needsReview => iso == null;
}

class ExpiryParser {
  static const _months = <String, int>{
    // English
    'jan': 1, 'january': 1, 'feb': 2, 'february': 2, 'mar': 3, 'march': 3,
    'apr': 4, 'april': 4, 'may': 5, 'jun': 6, 'june': 6, 'jul': 7,
    'july': 7, 'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9,
    'oct': 10, 'october': 10, 'nov': 11, 'november': 11, 'dec': 12,
    'december': 12,
    // Egyptian Arabic (Gregorian names used on packs and invoices)
    'يناير': 1, 'فبراير': 2, 'مارس': 3, 'ابريل': 4, 'أبريل': 4, 'إبريل': 4,
    'مايو': 5, 'يونيو': 6, 'يونيه': 6, 'يوليو': 7, 'يوليه': 7,
    'اغسطس': 8, 'أغسطس': 8, 'سبتمبر': 9, 'اكتوبر': 10, 'أكتوبر': 10,
    'نوفمبر': 11, 'ديسمبر': 12,
    // Levantine month names sometimes printed on imported packs
    'كانون الثاني': 1, 'شباط': 2, 'اذار': 3, 'آذار': 3, 'نيسان': 4,
    'ايار': 5, 'أيار': 5, 'حزيران': 6, 'تموز': 7, 'اب': 8, 'آب': 8,
    'ايلول': 9, 'أيلول': 9, 'تشرين الاول': 10, 'تشرين الأول': 10,
    'تشرين الثاني': 11, 'كانون الاول': 12, 'كانون الأول': 12,
  };

  static String _clean(String raw) => raw
      .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '')
      .replaceAllMapped(
        RegExp('[٠-٩]'),
        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
      )
      .replaceAll('٫', '.')
      .trim();

  static String _two(int n) => n.toString().padLeft(2, '0');

  static ParsedExpiry? _ymd(int y, int m, int d) {
    if (y < 100) y += 2000;
    if (y < 1990 || y > 2100 || m < 1 || m > 12 || d < 1) return null;
    final last = DateTime(y, m + 1, 0).day;
    if (d > last) return null;
    return ParsedExpiry(
      '${y.toString().padLeft(4, '0')}-${_two(m)}-${_two(d)}',
      '${y.toString().padLeft(4, '0')}/${_two(m)}',
    );
  }

  /// Month-only expiries (`03/2027`) mean "usable until the end of March".
  static ParsedExpiry? _ym(int y, int m) {
    if (y < 100) y += 2000;
    if (y < 1990 || y > 2100 || m < 1 || m > 12) return null;
    return _ymd(y, m, DateTime(y, m + 1, 0).day);
  }

  /// Excel stores dates as days since 1899-12-30 (1900 date system).
  static ParsedExpiry? fromExcelSerial(num serial) {
    if (!serial.isFinite || serial < 20000 || serial > 80000) return null;
    final date = DateTime.utc(1899, 12, 30).add(Duration(days: serial.floor()));
    return _ymd(date.year, date.month, date.day);
  }

  /// Reads every expiry format seen in Egyptian pharmacy files:
  /// `DD/MM/YYYY`, `DD-MM-YY`, `MM/YYYY`, `MM/YY`, `YYYY-MM-DD`, `YYYY/MM`,
  /// Excel serial numbers, and month names (`Mar 2027`, `مارس 2027`).
  /// Returns `iso == null` (needs review) instead of guessing.
  static ParsedExpiry parse(String? raw) {
    final s = _clean(raw ?? '');
    if (s.isEmpty || s == '-' || s == '0') return const ParsedExpiry(null, '');
    int i(String v) => int.parse(v);

    // YYYY-MM-DD (optionally with a time part)
    var m = RegExp(r'^(\d{4})[/\-.](\d{1,2})[/\-.](\d{1,2})').firstMatch(s);
    if (m != null) {
      return _ymd(i(m[1]!), i(m[2]!), i(m[3]!)) ?? ParsedExpiry(null, s);
    }
    // YYYY/MM
    m = RegExp(r'^(\d{4})[/\-.](\d{1,2})$').firstMatch(s);
    if (m != null) return _ym(i(m[1]!), i(m[2]!)) ?? ParsedExpiry(null, s);
    // DD/MM/YYYY or DD/MM/YY — Egypt writes day first.
    m = RegExp(r'^(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2}|\d{4})$').firstMatch(s);
    if (m != null) {
      return _ymd(i(m[3]!), i(m[2]!), i(m[1]!)) ?? ParsedExpiry(null, s);
    }
    // MM/YYYY or MM/YY
    m = RegExp(r'^(\d{1,2})[/\-.](\d{2}|\d{4})$').firstMatch(s);
    if (m != null) return _ym(i(m[2]!), i(m[1]!)) ?? ParsedExpiry(null, s);
    // Excel serial number that was not formatted as a date in the sheet.
    final serial = num.tryParse(s);
    if (serial != null) return fromExcelSerial(serial) ?? ParsedExpiry(null, s);
    // Month name + year ("Mar 2027", "مارس 2027", "2027 مارس", "03-Mar-2027")
    final lower = s.toLowerCase().replaceAll(RegExp(r'[,./\-_]+'), ' ');
    final year = RegExp(
      r'(\d{4}|\b\d{2}\b)',
    ).allMatches(lower).map((e) => e[0]!);
    final keys = _months.keys.toList()..sort((a, b) => b.length - a.length);
    for (final k in keys) {
      if (RegExp(
        '(^|\\s|\\d)${RegExp.escape(k)}(\$|\\s|\\d)',
      ).hasMatch(lower)) {
        final years = year.where((y) => y.length == 4).toList();
        final y = years.isNotEmpty
            ? i(years.first)
            : (year.isNotEmpty ? i(year.last) : null);
        if (y == null) break;
        final day = RegExp(r'^(\d{1,2})\s').firstMatch(lower);
        if (day != null && years.isNotEmpty) {
          return _ymd(y, _months[k]!, i(day[1]!)) ??
              _ym(y, _months[k]!) ??
              ParsedExpiry(null, s);
        }
        return _ym(y, _months[k]!) ?? ParsedExpiry(null, s);
      }
    }
    return ParsedExpiry(null, s);
  }
}

/// Where a cost number came from: the supplier invoice/report (exact) or a
/// calculation the pharmacy must confirm later (estimate).
enum CostSource { actual, fromDiscount, defaultMargin, unknown }

extension CostSourceLabel on CostSource {
  bool get isEstimate =>
      this == CostSource.fromDiscount || this == CostSource.defaultMargin;
  String get badge => switch (this) {
    CostSource.actual => 'فعلي',
    CostSource.fromDiscount => 'تقديري',
    CostSource.defaultMargin => 'تقديري',
    CostSource.unknown => 'غير معروف',
  };
  String get key => name;
  static CostSource parse(Object? v) => CostSource.values.firstWhere(
    (e) => e.name == v,
    orElse: () => CostSource.actual,
  );
}

class CostEstimate {
  /// Cost of one base unit in piastres.
  final num unitCostMinor;
  final CostSource source;
  const CostEstimate(this.unitCostMinor, this.source);
}

class PricingRules {
  /// Default pharmacy margin when the file has neither cost nor discount.
  /// Egyptian pharmacies usually get ~20% on local and ~15% on imported items.
  static double localMarginPct = 20;
  static double importedMarginPct = 15;

  /// Costs above this multiple of the selling price are treated as typos.
  static const double maxCostToPriceRatio = 2;

  static bool looksImported(String? category, String? vendor) {
    final t = '${category ?? ''} ${vendor ?? ''}'.toLowerCase();
    return t.contains('مستورد') || t.contains('import');
  }

  /// cost = public price × (1 − discount%). Falls back to the default margin.
  /// [knownUnitCostMinor] wins whenever it is a real positive number.
  static CostEstimate estimate({
    required num unitPriceMinor,
    num? knownUnitCostMinor,
    num? discountPct,
    bool imported = false,
  }) {
    // A recorded cost above twice the public price is a typo in the source
    // (PharmaFly's stock report has a few, e.g. 146,800 ج.م for 6 boxes);
    // it would turn the whole inventory margin negative. Estimate instead.
    final implausible =
        knownUnitCostMinor != null &&
        unitPriceMinor.isFinite &&
        unitPriceMinor > 0 &&
        knownUnitCostMinor > unitPriceMinor * maxCostToPriceRatio;
    if (knownUnitCostMinor != null &&
        knownUnitCostMinor.isFinite &&
        knownUnitCostMinor > 0 &&
        !implausible) {
      return CostEstimate(knownUnitCostMinor, CostSource.actual);
    }
    if (!unitPriceMinor.isFinite || unitPriceMinor <= 0) {
      return const CostEstimate(0, CostSource.unknown);
    }
    if (discountPct != null &&
        discountPct.isFinite &&
        discountPct > 0 &&
        discountPct < 100) {
      return CostEstimate(
        unitPriceMinor * (1 - discountPct / 100),
        CostSource.fromDiscount,
      );
    }
    final margin = imported ? importedMarginPct : localMarginPct;
    return CostEstimate(
      unitPriceMinor * (1 - margin / 100),
      CostSource.defaultMargin,
    );
  }

  /// Margin percent of the selling price; never NaN.
  static double marginPct(num priceMinor, num costMinor) {
    if (!priceMinor.isFinite || priceMinor <= 0 || !costMinor.isFinite) {
      return 0;
    }
    final v = (priceMinor - costMinor) / priceMinor * 100;
    return v.isFinite ? v.toDouble() : 0;
  }
}

/// "5 علب + 2 شريط" — never "0" just because a strip/unit size is unknown.
String packsLabel(int units, {int packUnits = 1, int? stripUnits}) {
  if (units == 0) return '0';
  final negative = units < 0;
  var left = units.abs();
  final pack = packUnits <= 0 ? 1 : packUnits;
  final parts = <String>[];
  if (pack > 1) {
    final packs = left ~/ pack;
    left %= pack;
    if (packs > 0) parts.add('$packs ${packs == 1 ? 'علبة' : 'علب'}');
    final strip = stripUnits ?? 0;
    if (strip > 1 && strip < pack) {
      final strips = left ~/ strip;
      left %= strip;
      if (strips > 0) parts.add('$strips ${strips == 1 ? 'شريط' : 'شرائط'}');
    }
    if (left > 0) parts.add('$left ${left == 1 ? 'وحدة' : 'وحدات'}');
  } else {
    parts.add('$left ${left == 1 ? 'وحدة' : 'وحدات'}');
  }
  return '${negative ? '-' : ''}${parts.join(' + ')}';
}

/// How an item stands for sale today.
enum SaleStatus { available, low, zeroStock, expiredOnly, inactive }

extension SaleStatusText on SaleStatus {
  String get label => switch (this) {
    SaleStatus.available => 'متاح',
    SaleStatus.low => 'قارب على النفاد',
    SaleStatus.zeroStock => 'الرصيد مسجل صفر بالمخزن',
    SaleStatus.expiredOnly => 'منتهي الصلاحية',
    SaleStatus.inactive => 'موقوف',
  };

  /// Only confirmed-expired stock is a hard block. Zero stock can be
  /// overridden by the cashier ("sell anyway").
  bool get hardBlocked =>
      this == SaleStatus.expiredOnly || this == SaleStatus.inactive;
}

/// Why an item appears in the shortages report.
enum ShortageReason { outOfStock, belowMinimum, fastMoving }

class ShortageLine {
  final String productId, name;
  final int stock, minimum, monthlySales, suggested;
  final ShortageReason reason;
  final String supplier;
  final double? bestDiscount;
  const ShortageLine({
    required this.productId,
    required this.name,
    required this.stock,
    required this.minimum,
    required this.monthlySales,
    required this.suggested,
    required this.reason,
    this.supplier = '',
    this.bestDiscount,
  });

  String reasonText({int packUnits = 1, int? stripUnits}) => switch (reason) {
    ShortageReason.outOfStock => 'نفد تماماً (الرصيد 0)',
    ShortageReason.belowMinimum =>
      'أقل من حد الطلب (متبقي ${packsLabel(stock, packUnits: packUnits, stripUnits: stripUnits)} من ${packsLabel(minimum, packUnits: packUnits, stripUnits: stripUnits)})',
    ShortageReason.fastMoving => 'معدل سحب مرتفع',
  };
}

class ShortageRules {
  /// [stock] and [minimum] are base units; [monthlySales] base units sold in
  /// the last 30 days. Returns null when the item does not need ordering.
  static ShortageReason? classify({
    required int stock,
    required int minimum,
    required int monthlySales,
  }) {
    if (stock <= 0) return ShortageReason.outOfStock;
    if (stock <= minimum) return ShortageReason.belowMinimum;
    // Less than ~10 days of cover at the current monthly rate.
    if (monthlySales > 0 && stock * 3 < monthlySales) {
      return ShortageReason.fastMoving;
    }
    return null;
  }

  /// Order enough for one month of sales (or twice the minimum), rounded up
  /// to whole packs.
  static int suggestedOrder({
    required int stock,
    required int minimum,
    required int monthlySales,
    int packUnits = 1,
  }) {
    final target = monthlySales > 0
        ? (monthlySales > minimum * 2 ? monthlySales : minimum * 2)
        : minimum * 2;
    final need = target - (stock < 0 ? 0 : stock);
    if (need <= 0) return 0;
    final pack = packUnits <= 0 ? 1 : packUnits;
    return ((need + pack - 1) ~/ pack) * pack;
  }
}
