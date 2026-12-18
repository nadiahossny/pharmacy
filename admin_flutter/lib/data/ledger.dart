import 'dart:math';
import 'pharmacy_rules.dart';

typedef Json = Map<String, dynamic>;

int piastres(num value) {
  if (!value.isFinite || value < 0) throw ArgumentError('المبلغ غير صحيح');
  if ((value * 100 - (value * 100).round()).abs() > 0.000001) {
    throw ArgumentError('المبلغ لازم يكون بحد أقصى رقمين بعد العلامة العشرية.');
  }
  return (value * 100).round();
}

String normalize(String value) => value
    .toLowerCase()
    .trim()
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll('ى', 'ي')
    .replaceAll(RegExp(r'[\u064B-\u065F]'), '')
    .replaceAll(RegExp(r'\s+'), ' ');

/// Parses PharmaFly `Packs:Units` strings (e.g. `12028:0`, `5:3`, `١٠:٢`) or numeric strings.
(int packs, int units) parsePacksUnits(String raw, {int unitsPerPack = 1}) {
  final packSize = max(1, unitsPerPack);
  final cleaned = raw
      .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '')
      .replaceAll(',', '')
      .replaceAllMapped(
        RegExp('[٠-٩]'),
        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
      )
      .trim();
  if (cleaned.isEmpty) return (0, 0);
  if (cleaned.contains(':')) {
    final parts = cleaned.split(':');
    final p = int.tryParse(parts[0].trim()) ?? 0;
    final u = parts.length > 1 ? (int.tryParse(parts[1].trim()) ?? 0) : 0;
    if (p < 0 || u < 0) return (0, 0);
    return (p + u ~/ packSize, u % packSize);
  }
  final asInt = int.tryParse(cleaned);
  if (asInt != null) {
    return asInt < 0 ? (0, 0) : (asInt, 0);
  }
  final asNum = num.tryParse(cleaned);
  if (asNum != null && asNum.isFinite && asNum > 0) {
    final total = (asNum * packSize).round();
    return (total ~/ packSize, total % packSize);
  }
  return (0, 0);
}

/// Sales speed and movement per product, rebuilt by the repository whenever
/// its documents change. Kept here so every screen that reads
/// [Product.minimum] agrees on the same reorder point.
class SalesVelocity {
  /// Average base units sold per week over the last 28 days.
  static Map<String, int> weeklyUnits = const {};

  /// Products that appear on any sale, purchase or stock receipt line.
  static Set<String> moved = const {};

  static Object? _source;
  static String _day = '';

  /// Rebuilds both indexes from [documents]; a no-op when the same list is
  /// passed again (the repository keeps list identity when nothing changed).
  static void rebuild(List<Json> documents, DateTime now) {
    final day = '${now.year}-${now.month}-${now.day}';
    if (identical(_source, documents) && day == _day) return;
    _source = documents;
    _day = day;
    final since = now.subtract(const Duration(days: 28));
    final sold = <String, int>{};
    final seen = <String>{};
    for (final d in documents) {
      final type = d['type'];
      if (type != 'sale' && type != 'purchase' && type != 'stock_receipt') {
        continue;
      }
      if (d['voided'] == true) continue;
      final lines = d['lines'];
      if (lines is! List) continue;
      final at = type == 'sale' ? DateTime.tryParse('${d['at'] ?? ''}') : null;
      final recent = at != null && !at.isBefore(since);
      for (final l in lines.whereType<Map>()) {
        final id = l['product_id'];
        if (id is! String || id.isEmpty) continue;
        seen.add(id);
        if (!recent) continue;
        sold[id] =
            (sold[id] ?? 0) +
            ((l['quantity'] as num? ?? 0) * (l['unit_size'] as num? ?? 1))
                .round();
      }
    }
    weeklyUnits = {
      for (final e in sold.entries)
        if (e.value > 0) e.key: (e.value + 3) ~/ 4,
    };
    moved = seen;
  }

  /// Test helper: forget everything.
  static void reset() {
    _source = null;
    _day = '';
    weeklyUnits = const {};
    moved = const {};
  }
}

class Product {
  final Json data;
  Product(Json value) : data = Map<String, dynamic>.from(value);
  String get id => data['id'] as String;
  String get name => data['name'] as String;
  int get version => data['version'] as int? ?? 0;
  int get price => data['price_minor'] as int? ?? 0;
  /// Unit cost in piastres. Uses the recorded cost, then the batch costs,
  /// then an estimate (price − discount, or the default margin) so totals are
  /// never blank. Check [costSource] to tell exact from estimated.
  num get cost => costEstimate.unitCostMinor;
  late final CostEstimate costEstimate = _costEstimate();
  CostSource get costSource => costEstimate.source;
  CostEstimate _costEstimate() {
    num? known = data['cost_minor'] as num?;
    // Stock received on real purchase invoices beats a stale imported cost:
    // weighted average of the purchase batches still on hand.
    final purchased = _rawBatches
        .where(
          (b) =>
              b['purchase_id'] != null &&
              (b['cost_minor'] as num? ?? 0) > 0 &&
              (b['quantity'] as int? ?? 0) > 0,
        )
        .toList();
    if (purchased.isNotEmpty) {
      final qty = purchased.fold<int>(0, (s, b) => s + (b['quantity'] as int));
      known =
          purchased.fold<num>(
            0,
            (s, b) => s + (b['quantity'] as int) * (b['cost_minor'] as num),
          ) /
          qty;
    } else if (known == null || known <= 0) {
      final priced = _rawBatches
          .where((b) => (b['cost_minor'] as num? ?? 0) > 0)
          .toList();
      if (priced.isNotEmpty) {
        final qty = priced.fold<int>(0, (s, b) => s + max(0, b['quantity'] as int? ?? 0));
        known = qty <= 0
            ? priced.last['cost_minor'] as num
            : priced.fold<num>(
                    0,
                    (s, b) => s + max(0, b['quantity'] as int? ?? 0) * (b['cost_minor'] as num),
                  ) /
                  qty;
      }
    }
    final stored = data['cost_source'];
    final estimate = PricingRules.estimate(
      unitPriceMinor: price,
      knownUnitCostMinor: known,
      discountPct: data['discount_pct'] as num?,
      imported: PricingRules.looksImported(
        data['category'] as String?,
        data['primary_vendor'] as String?,
      ),
    );
    // A cost the importer itself estimated stays labelled as an estimate.
    if (estimate.source == CostSource.actual && stored != null) {
      return CostEstimate(estimate.unitCostMinor, CostSourceLabel.parse(stored));
    }
    return estimate;
  }

  String get barcode => '${data['barcode'] ?? ''}';
  String get sourceCode => '${data['source_id'] ?? id}';
  String get category => '${data['category'] ?? 'General'}';
  String get primaryVendor =>
      '${data['primary_vendor'] ?? data['supplier'] ?? data['manufacturer'] ?? ''}';
  String get lastSupplier =>
      '${data['last_supplier'] ?? data['last_vendor'] ?? data['supplier'] ?? ''}';
  String get warehouse =>
      '${(data['warehouse'] as String?)?.isNotEmpty == true ? data['warehouse'] : 'Main'}';
  num get discountPct => (data['discount_pct'] as num?) ?? 0;
  num get extraDiscount => (data['extra_discount'] as num?) ?? 0;
  num get taxPct => (data['tax'] as num?) ?? 0;
  num get avgCost => (data['avg_cost'] as num?) ?? ((cost * pack) / 100);
  num get avgCostPct => (data['avg_cost_pct'] as num?) ?? 0;
  int get currentPacks => pack > 0 ? stock ~/ pack : stock;
  int get currentUnits => pack > 0 ? stock % pack : 0;
  int get pack => data['pack_units'] as int? ?? 1;
  int priceFor(int size) => size == 1
      ? price
      : size == pack
      ? (data['pack_price_minor'] as int? ?? price * size)
      : size == (data['strip_units'] as int? ?? 0)
      ? (data['strip_price_minor'] as int? ?? price * size)
      : price * size;
  /// Reorder point (حد الطلب) in base units.
  ///
  /// A value the owner typed (`min_stock_manual`, or any stored value other
  /// than the old blanket default of 5) wins. Otherwise it is about one week
  /// of sales rounded up to whole packs, and at least one pack, so an item
  /// that never sells still asks for one box when it runs out.
  int get minimum {
    final stored = data['min_stock_alert'];
    if (stored is int && (data['min_stock_manual'] == true || stored != 5)) {
      return stored;
    }
    return autoMinimum;
  }

  /// The automatic reorder point, ignoring any manual value.
  int get autoMinimum {
    final size = pack <= 0 ? 1 : pack;
    final weekly = SalesVelocity.weeklyUnits[id] ?? 0;
    final packs = weekly <= 0 ? 1 : (weekly + size - 1) ~/ size;
    return max(1, packs) * size;
  }

  /// True when the reorder point was typed by the owner.
  bool get hasManualMinimum {
    final stored = data['min_stock_alert'];
    return stored is int && (data['min_stock_manual'] == true || stored != 5);
  }

  /// The item was ever stocked, bought or listed in PharmaFly's stock
  /// report. Catalog-only items (most of the 22k PharmaFly list) are false
  /// unless the app has since sold or bought them ([SalesVelocity.moved]).
  bool get everMoved =>
      _rawBatches.isNotEmpty ||
      data['last_supplier'] != null ||
      data['sales_value'] != null ||
      SalesVelocity.moved.contains(id);
  List<Json> get batches => _rawBatches
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
  late final List<Map> _rawBatches = (data['batches'] as List? ?? [])
      .cast<Map>();
  late final int stock = _rawBatches.fold(
    0,
    (n, b) => n + (b['quantity'] as int? ?? 0),
  );

  static bool _expired(Map b, DateTime now) {
    final raw = b['expiry_date'] as String?;
    if (raw == null || raw.isEmpty) return false;
    final d = DateTime.tryParse(raw);
    return d != null && d.isBefore(DateTime(now.year, now.month, now.day));
  }

  /// Units that may be sold today: dated stock that is not expired PLUS stock
  /// whose expiry is still unknown (flagged "needs review", never blocked).
  int usable(DateTime now) => _rawBatches
      .where((b) => !_expired(b, now))
      .fold(0, (n, b) => n + max(0, b['quantity'] as int? ?? 0));

  /// Units confirmed expired (expiry date before today). These are blocked.
  int expiredUnits(DateTime now) => _rawBatches
      .where((b) => _expired(b, now))
      .fold(0, (n, b) => n + max(0, b['quantity'] as int? ?? 0));

  /// Units on hand whose expiry date is missing ("تاريخ صلاحية غير محدد").
  late final int undatedUnits = _rawBatches
      .where((b) => (b['expiry_date'] as String? ?? '').isEmpty)
      .fold(0, (n, b) => n + max(0, b['quantity'] as int? ?? 0));

  /// Nearest known, not-yet-expired expiry date (or null).
  DateTime? nearestExpiry(DateTime now) {
    DateTime? best;
    for (final b in _rawBatches) {
      if ((b['quantity'] as int? ?? 0) <= 0 || _expired(b, now)) continue;
      final d = DateTime.tryParse(b['expiry_date'] as String? ?? '');
      if (d != null && (best == null || d.isBefore(best))) best = d;
    }
    return best;
  }

  bool get isActive => data['is_active'] != false;
  int? get stripUnits => data['strip_units'] as int?;

  SaleStatus saleStatus(DateTime now) {
    if (!isActive) return SaleStatus.inactive;
    final sellable = usable(now);
    if (sellable <= 0) {
      return expiredUnits(now) > 0 ? SaleStatus.expiredOnly : SaleStatus.zeroStock;
    }
    return sellable <= minimum ? SaleStatus.low : SaleStatus.available;
  }

  bool matches(String query) => normalize(
    '${data['name']} ${data['name_ar'] ?? ''} '
    '${data['barcode'] ?? ''} ${(data['aliases'] as List? ?? []).join(' ')} '
    '${data['generic_name'] ?? ''}',
  ).contains(normalize(query));
  Product changed(Json changes) =>
      Product({...data, ...changes, 'version': version + 1});
}

class SaleLine {
  final String productId;
  final int quantity, unitPrice, unitSize, discount;
  final String? manualName, manualReason;

  /// Cashier chose "بيع على أي حال" for an item whose recorded stock is
  /// zero. The missing units are posted against the virtual batch
  /// `unrecorded-stock` so the owner can correct the count later.
  final bool overrideStock;
  bool get isManual => manualName != null;
  const SaleLine(
    this.productId,
    this.quantity,
    this.unitPrice, {
    this.unitSize = 1,
    this.discount = 0,
    this.overrideStock = false,
  }) : manualName = null,
       manualReason = null;
  const SaleLine.manual(
    String name,
    this.quantity,
    this.unitPrice, {
    required String reason,
    this.discount = 0,
  }) : productId = '',
       unitSize = 1,
       overrideStock = false,
       manualName = name,
       manualReason = reason;
  int get gross => quantity * unitPrice;
  int get net => gross - discount;
  Json toJson() => {
    'product_id': isManual ? null : productId,
    if (isManual) ...{
      'manual': true,
      'name': manualName,
      'manual_reason': manualReason,
    },
    'quantity': quantity,
    'unit_price_minor': unitPrice,
    'unit_size': unitSize,
    'discount_minor': discount,
    if (overrideStock) 'stock_override': true,
  };
}

/// Virtual batch for units sold while the recorded stock was zero.
const unrecordedStockBatch = 'unrecorded-stock';

/// Largest-remainder allocation keeps invoice discounts exact to one piastre.
List<int> allocate(int amount, List<int> weights) {
  final sum = weights.fold(0, (a, b) => a + b);
  if (amount < 0 || weights.any((v) => v < 0) || amount > sum) {
    throw ArgumentError('الخصم أكبر من الفاتورة');
  }
  if (sum == 0) return List.filled(weights.length, 0);
  final result = weights.map((w) => amount * w ~/ sum).toList();
  final order = List.generate(weights.length, (i) => i)
    ..sort(
      (a, b) =>
          (amount * weights[b] % sum).compareTo(amount * weights[a] % sum),
    );
  var remainder = amount - result.fold(0, (a, b) => a + b);
  for (final i in order) {
    if (remainder-- <= 0) break;
    result[i]++;
  }
  return result;
}

/// Saleable returns recover their exact original batch cost. Quarantined
/// returns reduce revenue without restoring an inventory asset.
num? knownLineMargin(Json line, Iterable<Json> returns) {
  if (line['manual'] == true) return null;
  final allocations = (line['allocations'] as List).cast<Json>();
  if (allocations.any((a) => a['cost_minor'] == null)) {
    return null;
  }
  final cost = allocations.fold<num>(
    0,
    (n, a) => n + (a['quantity'] as int) * (a['cost_minor'] as num),
  );
  num restored = 0;
  var refunded = 0, prior = 0;
  for (final r in returns) {
    final quantity = r['quantity'] as int;
    if (r['saleable'] == true) {
      var skip = r['prior_quantity'] as int? ?? prior, left = quantity;
      for (final a in allocations) {
        final ignored = min(skip, a['quantity'] as int);
        skip -= ignored;
        final take = min(left, (a['quantity'] as int) - ignored);
        restored += take * (a['cost_minor'] as num);
        left -= take;
      }
    }
    prior += quantity;
    refunded += r['total_minor'] as int;
  }
  return (line['net_minor'] as int) - refunded - cost + restored;
}

class Shortage {
  final int quantity;
  final double? coverageDays;
  final String basis;
  const Shortage(this.quantity, this.coverageDays, this.basis);
  static Shortage calculate({
    required Product product,
    required int sold,
    required int historyDays,
    required int incoming,
    required DateTime now,
    int lead = 2,
    int review = 7,
    int safety = 3,
    int windowDays = 28,
  }) {
    if (windowDays < 1 ||
        windowDays > 365 ||
        [lead, review, safety, incoming].any((n) => n < 0)) {
      throw ArgumentError('إعدادات النواقص غير صحيحة');
    }
    final available = product.usable(now);
    int rounded(int n) => max(0, (n / product.pack).ceil() * product.pack);
    if (historyDays < windowDays || sold <= 0) {
      final target =
          product.data['target_units'] as int? ?? product.minimum * 2;
      return Shortage(
        available <= product.minimum
            ? rounded(target - available - incoming)
            : 0,
        null,
        'Minimum / target; insufficient sales history',
      );
    }
    final rate = sold / windowDays;
    final coverage = available / rate;
    return Shortage(
      coverage <= lead + safety
          ? rounded(
              (rate * (lead + review + safety)).ceil() - available - incoming,
            )
          : 0,
      coverage,
      '$windowDays-day net sales; review stockout periods and expiry before ordering',
    );
  }
}
