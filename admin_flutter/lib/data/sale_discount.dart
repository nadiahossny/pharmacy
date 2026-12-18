import 'ledger.dart';

enum DiscountMode { amount, percent }

class SaleDiscount {
  final DiscountMode mode;

  /// Piastres for amount; hundredths of a percent for percent.
  final int value;
  const SaleDiscount({this.mode = DiscountMode.amount, this.value = 0});
  factory SaleDiscount.fromInput(DiscountMode mode, String text) {
    final normalized = text
        .replaceAllMapped(
          RegExp('[٠-٩]'),
          (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
        )
        .replaceAll('٫', '.')
        .replaceAll(',', '')
        .trim();
    final n = num.tryParse(normalized);
    if (n == null) throw ArgumentError('اكتب قيمة صحيحة');
    final v = piastres(n);
    if (mode == DiscountMode.percent && v >= 10000) {
      throw ArgumentError('نسبة الخصم لازم تكون أقل من ١٠٠٪');
    }
    return SaleDiscount(mode: mode, value: v);
  }
  int on(int gross) {
    final amount = mode == DiscountMode.amount
        ? value
        : (gross * value + 5000) ~/ 10000;
    if (gross < 0 || value < 0 || amount > gross) {
      throw ArgumentError('الخصم أكبر من القيمة');
    }
    if (gross > 0 && amount >= gross) {
      throw ArgumentError('الخصم مينفعش يلغي كامل قيمة الفاتورة');
    }
    return amount;
  }
}
