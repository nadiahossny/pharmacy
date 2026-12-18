import 'ledger.dart';
import 'pharmacy_rules.dart';

/// One row of the actionable shortages report (تقرير النواقص).
class ShortageReportRow {
  final Product product;
  final ShortageLine line;

  /// False for catalog-only items that were never sold, bought or stocked.
  /// The shortages screen hides those behind their own filter.
  final bool moved;
  const ShortageReportRow(this.product, this.line, {this.moved = true});

  String get reason => line.reasonText(
    packUnits: product.pack,
    stripUnits: product.stripUnits,
  );
  String get stockLabel => packsLabel(
    line.stock,
    packUnits: product.pack,
    stripUnits: product.stripUnits,
  );
  String get minimumLabel => packsLabel(
    line.minimum,
    packUnits: product.pack,
    stripUnits: product.stripUnits,
  );
  String get monthlyLabel => packsLabel(
    line.monthlySales,
    packUnits: product.pack,
    stripUnits: product.stripUnits,
  );
  int get suggestedPacks =>
      product.pack <= 1 ? line.suggested : line.suggested ~/ product.pack;
  String get suggestedLabel => product.pack <= 1
      ? '${line.suggested} وحدة'
      : '$suggestedPacks ${suggestedPacks == 1 ? 'علبة' : 'علب'}';
  String get supplierLabel {
    final d = line.bestDiscount;
    final s = line.supplier.isEmpty ? '—' : line.supplier;
    return d == null || d <= 0 ? s : '$s · خصم ${d.toStringAsFixed(d % 1 == 0 ? 0 : 1)}%';
  }
}

class ShortageReport {
  /// Builds the report from the local ledger. Runs once per catalog refresh,
  /// never per keystroke. [now] is injectable for tests.
  static List<ShortageReportRow> build({
    required List<Product> products,
    required List<Json> documents,
    List<Json> supplierOffers = const [],
    DateTime? now,
  }) {
    final today = now ?? DateTime.now();
    final since = today.subtract(const Duration(days: 30));

    // Units sold per product in the last 30 days.
    final sold = <String, int>{};
    // Products on any sale / purchase / receipt line, at any date.
    final touched = <String>{};
    // Latest purchase supplier + discount per product.
    final lastPurchase = <String, ({String supplier, double discount, String at})>{};
    for (final d in documents) {
      final type = d['type'];
      if (type == 'stock_receipt' && d['voided'] != true) {
        for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
          final id = l['product_id'];
          if (id is String) touched.add(id);
        }
      } else if (type == 'sale') {
        final at = DateTime.tryParse('${d['at'] ?? ''}');
        final recent = at != null && !at.isBefore(since);
        for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
          final id = l['product_id'];
          if (id is! String) continue;
          touched.add(id);
          if (!recent) continue;
          sold[id] =
              (sold[id] ?? 0) +
              ((l['quantity'] as num? ?? 0) * (l['unit_size'] as num? ?? 1))
                  .round();
        }
      } else if ((type == 'purchase' || type == 'pharmafly_purchase') &&
          d['voided'] != true) {
        final at = '${d['invoice_date'] ?? d['at'] ?? ''}';
        final supplier = '${d['supplier_name'] ?? d['supplier'] ?? ''}';
        for (final l in (d['lines'] as List? ?? const []).whereType<Map>()) {
          final id = '${l['product_id'] ?? ''}';
          if (id.isEmpty) continue;
          touched.add(id);
          final prev = lastPurchase[id];
          if (prev != null && prev.at.compareTo(at) > 0) continue;
          final gross =
              (l['quantity'] as num? ?? 0) * (l['unit_price_minor'] as num? ?? 0);
          // App purchases store the net unit price (discount_minor ≈ 0), so
          // the real discount is the recorded base × extra percentages.
          final base = (l['base_discount_pct'] as num?)?.toDouble();
          final extra = (l['extra_discount_pct'] as num?)?.toDouble() ?? 0;
          final disc =
              (base == null
                  ? null
                  : 100 * (1 - (1 - base / 100) * (1 - extra / 100))) ??
              (l['discount_pct'] as num?)?.toDouble() ??
              (gross > 0
                  ? (l['discount_minor'] as num? ?? 0) / gross * 100
                  : 0.0);
          lastPurchase[id] = (supplier: supplier, discount: disc, at: at);
        }
      }
    }

    // Best current supplier offer per normalized product name.
    final bestOffer = <String, ({String supplier, double discount})>{};
    for (final o in supplierOffers) {
      final name = normalize('${o['normalized_name'] ?? o['drug_name'] ?? ''}');
      final disc = (o['discount_percentage'] as num? ?? o['discount'] as num?)
          ?.toDouble();
      if (name.isEmpty || disc == null) continue;
      final prev = bestOffer[name];
      if (prev == null || disc > prev.discount) {
        bestOffer[name] = (
          supplier: '${o['supplier_name'] ?? ''}',
          discount: disc,
        );
      }
    }

    final rows = <ShortageReportRow>[];
    for (final p in products) {
      if (!p.isActive ||
          p.id == 'demo-product' ||
          !isValidProductName(p.name)) {
        continue;
      }
      final stock = p.usable(today);
      final monthly = sold[p.id] ?? 0;
      final reason = ShortageRules.classify(
        stock: stock,
        minimum: p.minimum,
        monthlySales: monthly,
      );
      if (reason == null) continue;
      final offer = bestOffer[normalize(p.name)];
      final purchase = lastPurchase[p.id];
      final supplier = offer?.supplier.isNotEmpty == true
          ? offer!.supplier
          : (purchase?.supplier.isNotEmpty == true
                ? purchase!.supplier
                : (p.lastSupplier.isNotEmpty ? p.lastSupplier : p.primaryVendor));
      final discount =
          offer?.discount ??
          purchase?.discount ??
          (p.discountPct > 0 ? p.discountPct.toDouble() : null);
      rows.add(
        ShortageReportRow(
          p,
          ShortageLine(
            productId: p.id,
            name: p.name,
            stock: stock,
            minimum: p.minimum,
            monthlySales: monthly,
            suggested: ShortageRules.suggestedOrder(
              stock: stock,
              minimum: p.minimum,
              monthlySales: monthly,
              packUnits: p.pack,
            ),
            reason: reason,
            supplier: supplier,
            bestDiscount: discount,
          ),
          moved: p.everMoved || touched.contains(p.id),
        ),
      );
    }
    rows.sort((a, b) {
      final r = a.line.reason.index.compareTo(b.line.reason.index);
      return r != 0 ? r : a.line.name.compareTo(b.line.name);
    });
    return rows;
  }

  /// Plain text purchase order for WhatsApp (grouped by supplier).
  static String whatsappOrder(
    Iterable<ShortageReportRow> rows, {
    String pharmacyName = '',
    DateTime? now,
  }) {
    final date = (now ?? DateTime.now()).toIso8601String().substring(0, 10);
    final bySupplier = <String, List<ShortageReportRow>>{};
    for (final r in rows) {
      if (r.line.suggested <= 0) continue;
      final s = r.line.supplier.isEmpty ? 'بدون مورد محدد' : r.line.supplier;
      bySupplier.putIfAbsent(s, () => []).add(r);
    }
    final b = StringBuffer()
      ..writeln('*طلبية شراء${pharmacyName.isEmpty ? '' : ' — $pharmacyName'}*')
      ..writeln('التاريخ: $date');
    for (final e in bySupplier.entries) {
      b
        ..writeln()
        ..writeln('*المورد: ${e.key}*');
      var i = 1;
      for (final r in e.value) {
        b.writeln('${i++}. ${r.line.name} — ${r.suggestedLabel}');
      }
    }
    return b.toString().trim();
  }

  /// Tab-separated rows; pastes straight into Excel.
  static String excelOrder(Iterable<ShortageReportRow> rows) {
    final b = StringBuffer()
      ..writeln(
        [
          'اسم الصنف',
          'سبب النقص',
          'الرصيد الحالي',
          'حد الطلب',
          'معدل البيع الشهري',
          'الكمية المقترحة للطلب',
          'آخر مورد / أفضل خصم',
        ].join('\t'),
      );
    for (final r in rows) {
      b.writeln(
        [
          r.line.name,
          r.reason,
          r.stockLabel,
          r.minimumLabel,
          r.monthlyLabel,
          r.suggestedLabel,
          r.supplierLabel,
        ].map((c) => c.replaceAll('\t', ' ')).join('\t'),
      );
    }
    return b.toString();
  }
}
