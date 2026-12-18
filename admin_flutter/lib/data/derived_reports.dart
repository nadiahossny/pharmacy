import 'dart:math';
import 'ledger.dart';
import 'pharmacy_repository.dart';
import 'pharmacy_rules.dart';

class DerivedReports {
  static String cleanNum(num? n, {int maxDecimals = 2}) {
    if (n == null) return '';
    if (n == n.roundToDouble()) return '${n.round()}';
    return n
        .toStringAsFixed(maxDecimals)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  static List<Product> _activeProducts(PharmacyRepository repo) {
    final visible = repo.products
        .where(
          (p) => p.data['is_active'] != false && isValidProductName(p.name),
        )
        .toList();
    if (visible.length > 1) {
      return visible.where((p) => p.id != 'demo-product').toList();
    }
    return visible;
  }

  static List<Json>? _lastPurDocs;
  static int _lastPurDocsLen = -1;
  static List<Json>? _lastPurSups;
  static int _lastPurSupsLen = -1;
  static Map<String, ({String supplier, num discountPct, String at})>
  _lastPurCache = const {};

  static Map<String, ({String supplier, num discountPct, String at})>
  _lastPurchases(PharmacyRepository repo) {
    if (identical(repo.documents, _lastPurDocs) &&
        repo.documents.length == _lastPurDocsLen &&
        identical(repo.suppliers, _lastPurSups) &&
        repo.suppliers.length == _lastPurSupsLen) {
      return _lastPurCache;
    }
    final map = <String, ({String supplier, num discountPct, String at})>{};
    final supplierNames = {
      for (final s in repo.suppliers) '${s['id']}': '${s['name'] ?? ''}',
    };
    for (final d in repo.documents) {
      final type = d['type'];
      if (type != 'purchase' && type != 'pharmafly_purchase') continue;
      final at = '${d['invoice_date'] ?? d['at'] ?? ''}';
      final sup =
          '${d['supplier_name'] ?? supplierNames['${d['party_id']}'] ?? d['supplier'] ?? ''}';
      for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
        final pid = '${l['product_id'] ?? ''}';
        if (pid.isEmpty) continue;
        final prev = map[pid];
        if (prev != null && prev.at.compareTo(at) > 0) continue;
        final gross =
            ((l['quantity'] as num? ?? 0) * (l['unit_price_minor'] as num? ?? 0));
        final discMinor = (l['discount_minor'] as num? ?? 0);
        final discPct =
            (l['discount_pct'] as num?) ??
            (gross > 0 ? (discMinor / gross) * 100 : 0);
        map[pid] = (supplier: sup, discountPct: discPct, at: at);
      }
    }
    _lastPurDocs = repo.documents;
    _lastPurDocsLen = repo.documents.length;
    _lastPurSups = repo.suppliers;
    _lastPurSupsLen = repo.suppliers.length;
    return _lastPurCache = map;
  }

  static List<Json>? _stagnantDocs;
  static int _stagnantDocsLen = -1;
  static String? _stagnantCutoffKey;
  static Set<String> _stagnantCache = const {};

  static Set<String> _recentlySold(PharmacyRepository repo, DateTime cutoff) {
    final cutoffKey = cutoff.toIso8601String().substring(0, 10);
    if (identical(repo.documents, _stagnantDocs) &&
        repo.documents.length == _stagnantDocsLen &&
        cutoffKey == _stagnantCutoffKey) {
      return _stagnantCache;
    }
    final refs = <String>{};
    for (final d in repo.documents) {
      final type = d['type'];
      if (type != 'sale' && type != 'pharmafly_sale') continue;
      final rawDate = '${d['sale_date'] ?? d['at'] ?? ''}';
      final dt = DateTime.tryParse(rawDate);
      if (dt == null || dt.isBefore(cutoff)) continue;
      for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
        final pid = '${l['product_id'] ?? ''}'.trim();
        final code = '${l['code'] ?? l['source_id'] ?? ''}'.trim();
        if (pid.isNotEmpty) refs.add(pid);
        if (code.isNotEmpty) refs.add(code);
      }
    }
    _stagnantDocs = repo.documents;
    _stagnantDocsLen = repo.documents.length;
    _stagnantCutoffKey = cutoffKey;
    return _stagnantCache = refs;
  }

  static String _batchActualExpiry(Json batch) {
    final actual = '${batch['actual_expiry'] ?? ''}'.trim();
    if (actual.isNotEmpty) return actual;
    final exp = '${batch['expiry_date'] ?? ''}'.trim();
    final m = RegExp(r'^(\d{4})-(\d{2})').firstMatch(exp);
    if (m != null) return '${m.group(1)}/${m.group(2)}';
    return '';
  }

  /// Auto-calculated Shortages (`النواقص`) combining live stock levels,
  /// demand/reorder targets, explicit shortage requests, and last purchase info.
  static (List<String>, List<List<String>>) shortages(
    PharmacyRepository repo, {
    required bool isOwner,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final headers = [
      'الكود',
      'الاسم',
      'المطلوب',
      'ط',
      'السعر',
      'الموجود',
      'المتوسط',
      'المورد',
      'ملاحظات',
      'ن',
      'اخر شراء',
      if (isOwner) 'نسبة خصم اخر شراء',
    ];

    // Map latest purchase supplier & discount per product ID (memoized)
    final lastPurchaseByProduct = _lastPurchases(repo);

    final draftsByCode = <String, Json>{};
    final unmatchedDrafts = <Json>[];
    for (final d in repo.drafts.where((d) => d['type'] == 'shortage_request')) {
      final code = '${d['code'] ?? ''}'.trim();
      if (code.isNotEmpty) {
        draftsByCode[code] = d;
      } else {
        unmatchedDrafts.add(d);
      }
    }

    final rows = <List<String>>[];
    final handledDraftCodes = <String>{};

    for (final p in _activeProducts(repo)) {
      final code = p.sourceCode;
      final draft = draftsByCode[code];
      if (draft != null) handledDraftCodes.add(code);

      // Catalog-only items (never sold, bought or stocked) are not
      // shortages unless someone asked for them by hand.
      if (draft == null && !p.everMoved) continue;
      final usable = p.usable(refNow);
      final isShort = usable <= p.minimum || draft != null;
      if (!isShort) continue;

      final pack = max(1, p.pack);
      final targetUnits = (p.data['target_units'] as int?) ?? max(pack, p.minimum * 2);
      final autoReqPacks = max(0, ((targetUnits - usable) / pack).ceil());
      final reqPacks = draft != null
          ? (draft['requested'] as num? ?? autoReqPacks)
          : autoReqPacks;
      if (reqPacks <= 0 && draft == null) continue;

      final availablePacks = usable / pack;
      final avgPacks = targetUnits / pack;
      final price = p.priceFor(pack) / 100;
      final lp = lastPurchaseByProduct[p.id];
      final lastSup = (lp?.supplier.isNotEmpty == true)
          ? lp!.supplier
          : p.lastSupplier;
      final lastDisc = lp != null ? lp.discountPct : p.discountPct;

      rows.add([
        code,
        p.name,
        cleanNum(reqPacks),
        '${draft?['col_t'] ?? p.data['flag_t'] ?? ''}',
        cleanNum(price),
        cleanNum(availablePacks),
        cleanNum(avgPacks),
        '${draft?['supplier'] ?? p.primaryVendor}',
        '${draft?['notes'] ?? p.data['notes'] ?? ''}',
        '${draft?['col_n'] ?? p.data['flag_n'] ?? ''}',
        lastSup,
        if (isOwner) lastDisc > 0 ? '${cleanNum(lastDisc, maxDecimals: 3)}%' : '',
      ]);
    }

    // Add manual/unmatched shortage drafts
    for (final d in [
      ...draftsByCode.entries
          .where((e) => !handledDraftCodes.contains(e.key))
          .map((e) => e.value),
      ...unmatchedDrafts,
    ]) {
      rows.add([
        '${d['code'] ?? ''}',
        '${d['name'] ?? ''}',
        '${d['requested'] ?? ''}',
        '${d['col_t'] ?? ''}',
        '${d['price'] ?? ''}',
        '0',
        '${d['average'] ?? ''}',
        '${d['supplier'] ?? ''}',
        '${d['notes'] ?? ''}',
        '${d['col_n'] ?? ''}',
        '${d['last_vendor'] ?? ''}',
        if (isOwner) '${d['last_discount'] ?? ''}',
      ]);
    }

    return (headers, rows);
  }

  /// Auto-calculated Stagnant Items (`أصناف لم تباع من 90 يوم`):
  /// Items with current stock > 0 and no recorded sales in the last 90 days.
  static (List<String>, List<List<String>>) stagnant90Days(
    PharmacyRepository repo, {
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final cutoff = refNow.subtract(const Duration(days: 90));
    const headers = [
      'ID',
      'Name',
      'SalesPrice',
      'Qnt',
      'القيمة',
      'المورد',
      'فئة التصنيف',
    ];

    final recentlySoldRefs = _recentlySold(repo, cutoff);

    final rows = <List<String>>[];
    for (final p in _activeProducts(repo)) {
      if (p.stock <= 0) continue;
      if (recentlySoldRefs.contains(p.id) ||
          recentlySoldRefs.contains(p.sourceCode)) {
        continue;
      }
      final pack = max(1, p.pack);
      final packs = p.stock ~/ pack;
      final units = p.stock % pack;
      final price = p.priceFor(pack) / 100;
      final value = price * (packs + units / pack);
      rows.add([
        p.sourceCode,
        p.name,
        cleanNum(price),
        cleanNum(packs + units / pack),
        cleanNum(value),
        p.primaryVendor,
        p.category,
      ]);
    }

    return (headers, rows);
  }

  /// Detailed batch expiry rows (`takreer enteha2 el sala7eiia`).
  static (List<String>, List<List<String>>) expiryDetail(
    PharmacyRepository repo,
  ) {
    const headers = [
      'ID',
      'اسم الصنف',
      'اسم الصنف التفصيلى',
      'سعر البيع',
      'الصلاحية الفعلية',
      'العبوات',
      'الوحدات',
      'القيمة',
      'المورد الأساسى',
      'فئة التصنيف',
      'المخزن',
      'الصلاحية الافتراضية',
    ];
    final rows = <List<String>>[];
    for (final p in _activeProducts(repo)) {
      final pack = max(1, p.pack);
      final price = p.priceFor(pack) / 100;
      for (final b in p.batches) {
        final qty = (b['quantity'] as num?)?.toInt() ?? 0;
        if (qty <= 0) continue;
        final packs = qty ~/ pack;
        final units = qty % pack;
        final val = (b['sales_value'] as num?)?.toDouble() ??
            (price * (packs + units / pack));
        final actual = _batchActualExpiry(b);
        final defExp = '${b['default_expiry'] ?? actual}';
        rows.add([
          p.sourceCode,
          p.name,
          '${p.data['detail_name'] ?? p.name}',
          cleanNum(price),
          actual,
          '$packs',
          '$units',
          cleanNum(val),
          '${b['last_supplier'] ?? p.primaryVendor}',
          p.category,
          '${b['warehouse'] ?? p.warehouse}',
          defExp,
        ]);
      }
    }
    rows.sort((a, b) {
      final ae = a[4].isEmpty ? '9999/99' : a[4];
      final be = b[4].isEmpty ? '9999/99' : b[4];
      return ae.compareTo(be);
    });
    return (headers, rows);
  }

  /// Expiry alerts grouped by `YYYY/MM` with batch count, packs, units, and total value.
  static (List<String>, List<List<String>>) expiryGrouped(
    PharmacyRepository repo, {
    required bool isOwner,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final todayMonth =
        '${refNow.year.toString().padLeft(4, '0')}/${refNow.month.toString().padLeft(2, '0')}';
    final soonDate = refNow.add(const Duration(days: 90));
    final soonMonth =
        '${soonDate.year.toString().padLeft(4, '0')}/${soonDate.month.toString().padLeft(2, '0')}';

    final headers = [
      'الصلاحية (YYYY/MM)',
      'الحالة',
      'عدد التشغيلات',
      'العبوات',
      'الوحدات',
      'إجمالي قيمة البيع',
      if (isOwner) 'إجمالي التكلفة',
    ];

    final groups = <String, ({int count, int packs, int units, double sales, double cost})>{};
    for (final p in _activeProducts(repo)) {
      final pack = max(1, p.pack);
      final price = p.priceFor(pack) / 100;
      for (final b in p.batches) {
        final qty = (b['quantity'] as num?)?.toInt() ?? 0;
        if (qty <= 0) continue;
        final rawActual = _batchActualExpiry(b);
        final key = rawActual.isEmpty ? 'غير محدد' : rawActual;
        final packs = qty ~/ pack;
        final units = qty % pack;
        final salesVal = (b['sales_value'] as num?)?.toDouble() ??
            (price * (packs + units / pack));
        final unitCost = (b['cost_minor'] as num? ?? p.cost) / 100;
        final costVal = (b['cost_value'] as num?)?.toDouble() ?? (unitCost * qty);
        final cur = groups[key] ?? (count: 0, packs: 0, units: 0, sales: 0.0, cost: 0.0);
        groups[key] = (
          count: cur.count + 1,
          packs: cur.packs + packs,
          units: cur.units + units,
          sales: cur.sales + salesVal,
          cost: cur.cost + costVal,
        );
      }
    }

    final sortedKeys = groups.keys.toList()
      ..sort((a, b) {
        if (a.startsWith('غير محدد')) return 1;
        if (b.startsWith('غير محدد')) return -1;
        return a.compareTo(b);
      });

    final rows = <List<String>>[];
    for (final k in sortedKeys) {
      final g = groups[k]!;
      final status = k.startsWith('غير محدد')
          ? 'تحتاج مراجعة'
          : k.compareTo(todayMonth) < 0
              ? 'منتهي'
              : k.compareTo(soonMonth) <= 0
                  ? 'قريب (≤ 90 يوم)'
                  : 'ساري';
      rows.add([
        k,
        status,
        '${g.count}',
        '${g.packs}',
        '${g.units}',
        cleanNum(g.sales),
        if (isOwner) cleanNum(g.cost),
      ]);
    }
    return (headers, rows);
  }
}
