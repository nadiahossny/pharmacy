import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/shortage_report.dart';
import 'package:admin_flutter/providers/pos_provider.dart';

Product product(String id, {int pack = 10, List<Json> batches = const [], Json extra = const {}}) =>
    Product({
      'id': id,
      'name': 'ITEM $id TAB',
      'pack_units': pack,
      'price_minor': 100,
      'min_stock_alert': 5,
      'batches': batches,
      ...extra,
    });

Json sale(String productId, int qty, DateTime at, {int unitSize = 1}) => {
  'id': 'sale-$productId-${at.millisecondsSinceEpoch}',
  'type': 'sale',
  'at': at.toIso8601String(),
  'lines': [
    {'product_id': productId, 'quantity': qty, 'unit_size': unitSize},
  ],
};

void main() {
  final now = DateTime(2026, 12, 18, 12);
  setUp(SalesVelocity.reset);
  tearDown(SalesVelocity.reset);

  test('reorder point: no sales = one pack', () {
    SalesVelocity.rebuild(const [], now);
    expect(product('a').minimum, 10);
    expect(product('b', pack: 1).minimum, 1);
  });

  test('reorder point: about one week of sales, rounded up to packs', () {
    // 84 units in 28 days = 21 a week -> 3 packs of 10.
    SalesVelocity.rebuild([sale('a', 84, now.subtract(const Duration(days: 3)))], now);
    expect(SalesVelocity.weeklyUnits['a'], 21);
    expect(product('a').minimum, 30);
    // Sales older than 28 days do not count.
    SalesVelocity.rebuild([sale('a', 500, now.subtract(const Duration(days: 40)))], now);
    expect(product('a').minimum, 10);
  });

  test('a reorder point typed by the owner wins', () {
    SalesVelocity.rebuild([sale('a', 84, now)], now);
    expect(product('a', extra: {'min_stock_alert': 5, 'min_stock_manual': true}).minimum, 5);
    expect(product('a', extra: {'min_stock_alert': 40}).minimum, 40);
    expect(product('a', extra: {'min_stock_alert': 40}).hasManualMinimum, isTrue);
    expect(product('a').hasManualMinimum, isFalse);
  });

  test('shortages hide catalog-only items that never moved', () {
    final rows = ShortageReport.build(
      products: [
        product('catalog'),
        product('stocked', batches: [
          {'id': 'b1', 'quantity': 0, 'expiry_date': '2027-01-01'},
        ]),
        product('sold'),
        product('pf', extra: {'last_supplier': 'MED'}),
      ],
      documents: [sale('sold', 1, now.subtract(const Duration(days: 60)))],
      now: now,
    );
    final moved = {for (final r in rows) r.product.id: r.moved};
    expect(moved, {'catalog': false, 'stocked': true, 'sold': true, 'pf': true});
  });

  test('new sales are cash or credit only', () {
    final pos = PosProvider();
    pos.setPaymentMethod('card');
    expect(pos.paymentMethod, 'cash');
    pos.setPaymentMethod('vodafone_cash');
    expect(pos.paymentMethod, 'cash');
    pos.setPaymentMethod('deferred');
    expect(pos.paymentMethod, 'deferred');
  });
}
