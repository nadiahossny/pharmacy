import 'dart:math';

/// Purchase-invoice line pricing agreed with the pharmacy owner:
/// sequential compounding, never added discounts:
///   public × (1 − base%) × (1 − extra%), then × (1 + tax%) only if taxable.
/// Example: 100 × 0.80 × 0.95 = 76 (not 100 × 0.75 = 75).
class PurchaseMath {
  static double _pct(double v) => v.isFinite ? v.clamp(0.0, 100.0) / 100.0 : 0;

  /// Price per box after both discounts, before tax (EGP).
  static double unitBeforeTax({
    required double publicPrice,
    double baseDiscountPct = 0,
    double extraDiscountPct = 0,
  }) =>
      max(0.0, publicPrice) *
      (1 - _pct(baseDiscountPct)) *
      (1 - _pct(extraDiscountPct));

  /// Net price per box including tax (EGP).
  static double unitNet({
    required double publicPrice,
    double baseDiscountPct = 0,
    double extraDiscountPct = 0,
    double taxPct = 0,
  }) =>
      unitBeforeTax(
        publicPrice: publicPrice,
        baseDiscountPct: baseDiscountPct,
        extraDiscountPct: extraDiscountPct,
      ) *
      (1 + max(0.0, taxPct.isFinite ? taxPct : 0) / 100.0);

  /// Tax part (piastres) inside a tax-inclusive line total.
  static int taxInside(int lineTotalMinor, double taxPct) {
    if (taxPct <= 0 || lineTotalMinor <= 0) return 0;
    return lineTotalMinor - (lineTotalMinor / (1 + taxPct / 100.0)).round();
  }

  /// Base discount % of the newest posted purchase line for [productId].
  /// Same supplier first, then any supplier; null when never bought
  /// (the caller must then ask the user instead of guessing).
  static double? lastBaseDiscount(
    Iterable<Map<String, dynamic>> documents,
    String productId, {
    String? supplierId,
  }) {
    double? sameSupplier, anySupplier;
    String sameDate = '', anyDate = '';
    for (final d in documents) {
      if (d['type'] != 'purchase' || d['voided'] == true) continue;
      final date = '${d['invoice_date'] ?? d['created_at'] ?? ''}';
      for (final raw in (d['lines'] as List? ?? const [])) {
        if (raw is! Map || '${raw['product_id']}' != productId) continue;
        final pct = raw['base_discount_pct'];
        if (pct is! num) continue;
        if (date.compareTo(anyDate) >= 0) {
          anyDate = date;
          anySupplier = pct.toDouble();
        }
        if (supplierId != null &&
            d['party_id'] == supplierId &&
            date.compareTo(sameDate) >= 0) {
          sameDate = date;
          sameSupplier = pct.toDouble();
        }
      }
    }
    return sameSupplier ?? anySupplier;
  }

  /// Cost per box after free bonus boxes: line net ÷ (bought + bonus).
  static double netUnitCostAfterBonus({
    required int lineTotalMinor,
    required double boughtBoxes,
    required double bonusBoxes,
  }) {
    final all = boughtBoxes + bonusBoxes;
    if (all <= 0) return 0;
    return lineTotalMinor / 100.0 / all;
  }
}
