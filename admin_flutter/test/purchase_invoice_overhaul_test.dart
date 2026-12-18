// Purchase invoices overhaul (Dec 2026): shared barcodes + picker, sequential
// discount math with tax / manual net / bonus, and editing / cancelling a
// posted purchase invoice with safety guards. Sales are not touched.
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/catalog_search.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/purchase_math.dart';
import 'package:admin_flutter/data/shortage_report.dart';
import 'package:admin_flutter/data/smart_catalog_matcher.dart';
import 'package:admin_flutter/services/smart_invoice_parser.dart';
import 'package:admin_flutter/views/purchase_invoice_screen.dart';
import 'package:admin_flutter/widgets/product_picker_dialog.dart';

void main() {
  group('Phase 1: shared barcodes', () {
    final a = Product({
      'id': 'a', 'name': 'Panadol Extra (GSK)', 'barcode': '06221025000017',
      'price_minor': 3000, 'pack_units': 1,
    });
    final b = Product({
      'id': 'b', 'name': 'Panadol Extra (Local)', 'barcode': '6221025000017',
      'price_minor': 2500, 'pack_units': 1,
    });
    final archived = Product({
      'id': 'c', 'name': 'Old item', 'barcode': '6221025000017',
      'price_minor': 1, 'pack_units': 1, 'is_active': false,
    });

    test('exact barcode returns every active item (leading zeros ok)', () {
      final hits = activeBarcodeMatches([a, b, archived], '6221025000017');
      expect(hits.map((p) => p.id), unorderedEquals(['a', 'b']));
      expect(activeBarcodeMatches([a, archived], '06221025000017').single.id, 'a');
      expect(activeBarcodeMatches([a, b], '999'), isEmpty);
    });

    test('smart matcher never guesses between items sharing a barcode', () {
      final row = SmartCatalogMatcher([a, b, archived]).matchSingleRow(
        index: 0,
        row: const ExtractedInvoiceRow(
          sourceRowNumber: 1,
          code: '6221025000017',
          itemName: 'Panadol Extra',
          quantity: 5,
        ),
        mode: SmartImportMode.vendorInvoice,
      );
      expect(row.matchedProduct, isNull);
      expect(row.initialStatus, SmartRowStatus.needsReview);
      expect(row.candidates.map((c) => c.product.id), unorderedEquals(['a', 'b']));
      expect(row.candidates.every((c) => c.exactCodeMatch), isTrue);
    });

    testWidgets('picker dialog lists both items and returns the chosen one',
        (tester) async {
      Product? picked;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async =>
                picked = await showBarcodeProductPicker(ctx, [a, b],
                    barcode: '6221025000017'),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Panadol Extra (GSK)'), findsOneWidget);
      expect(find.text('Panadol Extra (Local)'), findsOneWidget);
      await tester.tap(find.text('Panadol Extra (Local)'));
      await tester.pumpAndSettle();
      expect(picked?.id, 'b');
    });
  });

  group('Phase 2: line math', () {
    test('sequential compounding: 100 × 0.80 × 0.95 = 76, never 75', () {
      expect(PurchaseMath.unitNet(publicPrice: 100, baseDiscountPct: 20, extraDiscountPct: 5),
          closeTo(76, 1e-9));
      expect(PurchaseMath.unitNet(publicPrice: 100, baseDiscountPct: 20, extraDiscountPct: 5, taxPct: 14),
          closeTo(86.64, 1e-9));
      expect(PurchaseMath.taxInside(8664, 14), 1064);
    });

    PurchaseInvoiceLineState line({required double tax}) => PurchaseInvoiceLineState()
      ..selectProduct(Product({
        'id': 'p', 'name': 'Item', 'pack_units': 1, 'price_minor': 10000,
      }))
      ..boxesCtrl.text = '10'
      ..bonusCtrl.text = '2'
      ..discountCtrl.text = '20'
      ..extraDiscountCtrl.text = '5'
      ..taxCtrl.text = '${tax.round()}';

    test('item 1 (exempt): 760 total, cost after bonus 63.33, no tax', () {
      final l = line(tax: 0);
      expect(l.expectedLineTotalMinor, 76000);
      expect(l.taxLineMinor, 0);
      expect(l.netUnitCostAfterBonusEgp, closeTo(63.333, 1e-3));
      expect(l.grossLineMinor, 100000);
      expect(l.discountLineMinor, 24000);
      l.dispose();
    });

    test('item 2 (14% tax) + manual net override wins and holds', () {
      final l = line(tax: 14);
      expect(l.expectedLineTotalMinor, 86640);
      expect(l.taxLineMinor, 10640);
      expect(l.taxable, isTrue);
      l.netOverrideCtrl.text = '866.50';
      expect(l.expectedLineTotalMinor, 86650);
      expect(l.computedLineTotalMinor, 86640);
      expect(l.taxLineMinor, PurchaseMath.taxInside(86650, 14));
      l.setTaxable(false);
      expect(l.taxPct, 0);
      l.setTaxable(true);
      expect(l.taxPct, 14);
      l.dispose();
    });

    test('catalog defaults fill discount / extra / tax, no hidden 5% tax', () {
      final l = PurchaseInvoiceLineState()
        ..selectProduct(Product({
          'id': 'p', 'name': 'Item', 'pack_units': 1, 'price_minor': 10000,
          'discount_pct': 18, 'extra_discount': 3,
        }));
      expect(l.baseDiscountPct, 18);
      expect(l.extraDiscountPct, 3);
      expect(l.taxPct, 0);
      l.dispose();
    });

    test('product cost follows real purchase batches, not stale import cost', () {
      final p = Product({
        'id': 'p', 'name': 'Item', 'pack_units': 1, 'price_minor': 10000,
        'cost_minor': 9900,
        'batches': [
          {'id': 'b', 'quantity': 12, 'cost_minor': 76000 / 12, 'purchase_id': 'inv'},
        ],
      });
      expect(p.cost, closeTo(6333.33, 0.01));
    });
  });

  group('Phase 3: edit / cancel a posted purchase invoice', () {
    late Directory dir;
    late LocalDatabase db;
    late PharmacyRepository repo;
    final now = DateTime(2026, 12, 17, 12);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pharmacy-pe-');
      db = LocalDatabase(NativeDatabase(File('${dir.path}/t.sqlite')),
          Vault(SecretKey(List.filled(32, 7))));
      repo = PharmacyRepository(db,
          actorId: 'owner', deviceId: 'counter', counter: true, owner: true,
          clock: () => now);
      await repo.reload();
      for (final id in ['p1', 'p2']) {
        await repo.saveProduct({
          'id': id, 'name': 'صنف $id', 'price_minor': 10000, 'pack_units': 1,
        });
      }
      await repo.saveSupplier({'id': 's1', 'name': 'مخزن الأمل'});
    });
    tearDown(() async {
      repo.dispose();
      await db.close();
      await dir.delete(recursive: true);
    });

    Json lineFor(String pid, int qty, int unitMinor, {String? batchId}) => {
          'product_id': pid, 'name': 'صنف $pid', 'quantity': qty, 'unit_size': 1,
          'bonus': 2, 'unit_price_minor': unitMinor, 'discount_minor': 0,
          'batch_number': 'B-$pid', 'expiry_date': '2028-06-30',
          'batch_id': ?batchId,
        };

    Future<Json> post() async {
      await repo.receivePurchase({
        'id': 'inv1', 'party_id': 's1', 'reference': 'R-1', 'paid_minor': 0,
        'invoice_date': '2026-12-10',
        'lines': [lineFor('p1', 10, 7600), lineFor('p2', 10, 8664)],
      });
      return repo.documents.firstWhere((d) => d['id'] == 'inv1');
    }

    int stock(String id) => repo.productIndex[id]!.stock;

    test('delete item 2 + item 1 qty 10→5: total, stock and balance follow', () async {
      final doc = await post();
      expect(doc['invoice_date'], '2026-12-10');
      expect(stock('p1'), 12);
      expect(stock('p2'), 12);
      expect(repo.balance('s1', supplier: true), 76000 + 86640);
      final l1 = (doc['lines'] as List).first as Map;
      await repo.updatePurchase('inv1', {
        'party_id': 's1', 'reference': 'R-1', 'paid_minor': 0,
        'lines': [lineFor('p1', 5, 7600, batchId: l1['batch_id'] as String)],
      });
      final edited = repo.documents.firstWhere((d) => d['id'] == 'inv1');
      expect(edited['total_minor'], 38000);
      expect(edited['version'], 2);
      expect(stock('p1'), 7, reason: '5 bought + 2 bonus');
      expect(stock('p2'), 0, reason: 'its batch is removed');
      expect(repo.balance('s1', supplier: true), 38000);
      final cmds = (await db.queue()).map((r) => r['command'] as Json).toList();
      expect(cmds.any((c) => c['operation'] == 'purchase_edit'), isTrue);
    });

    test('guards: sold units block delete / void / going below them', () async {
      final doc = await post();
      final l1 = (doc['lines'] as List).first as Map;
      await repo.postSale(
        id: repo.uuid(),
        lines: [const SaleLine('p1', 1, 10000)],
        invoiceDiscount: 0, paid: 10000, method: 'cash',
      );
      // Remove item 1 -> blocked.
      await expectLater(
        repo.updatePurchase('inv1', {
          'party_id': 's1', 'reference': 'R-1',
          'lines': [lineFor('p2', 10, 8664,
              batchId: ((doc['lines'] as List)[1] as Map)['batch_id'] as String)],
        }),
        throwsA(predicate((e) => '$e'.contains('اتباع أو اترجع'))),
      );
      // Cancel whole invoice -> blocked.
      await expectLater(
        repo.voidPurchase('inv1'),
        throwsA(predicate((e) => '$e'.contains('مينفعش تلغي الفاتورة'))),
      );
      // Empty invoice is never saved.
      await expectLater(
        repo.updatePurchase('inv1', {'party_id': 's1', 'reference': 'R-1', 'lines': []}),
        throwsA(predicate((e) => '$e'.contains('فاتورة فاضية'))),
      );
      // Reducing below what was sold is blocked, at it is allowed.
      final b1 = l1['batch_id'] as String;
      await expectLater(
        repo.updatePurchase('inv1', {
          'party_id': 's1', 'reference': 'R-1',
          'lines': [
            {...lineFor('p1', 0, 7600, batchId: b1), 'quantity': 0, 'bonus': 0},
          ],
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(stock('p1'), 11);
      expect(repo.documents.firstWhere((d) => d['id'] == 'inv1')['version'], 1,
          reason: 'nothing changed after refused edits');
    });

    test('cancel a fresh unsold invoice: stock and supplier account reversed', () async {
      await post();
      await repo.voidPurchase('inv1');
      final doc = repo.documents.firstWhere((d) => d['id'] == 'inv1');
      expect(doc['voided'], isTrue);
      expect(doc['lines'], isEmpty);
      expect((doc['voided_lines'] as List).length, 2);
      expect(stock('p1'), 0);
      expect(stock('p2'), 0);
      expect(repo.balance('s1', supplier: true), 0);
      await expectLater(repo.voidPurchase('inv1'), throwsStateError);
    });

    test('a cancelled invoice number can be entered again; an active one cannot',
        () async {
      await post();
      Future<void> again(String id) => repo.receivePurchase({
            'id': id, 'party_id': 's1', 'reference': 'R-1', 'paid_minor': 0,
            'invoice_date': '2026-12-10',
            'lines': [lineFor('p1', 10, 7600)],
          });
      await expectLater(
        again('inv2'),
        throwsA(predicate((e) => '$e'.contains('متسجلة قبل كده'))),
      );
      await repo.voidPurchase('inv1');
      await again('inv3');
      expect(repo.documents.where((d) => d['reference'] == 'R-1').length, 2);
      expect(stock('p1'), 12);
      await expectLater(
        again('inv4'),
        throwsA(predicate((e) => '$e'.contains('متسجلة قبل كده'))),
      );
      final sql = File(
        '../supabase/migrations/20261218000000_reuse_cancelled_purchase_number.sql',
      ).readAsStringSync();
      expect(sql, contains("body->'voided' is distinct from 'true'::jsonb"));
      expect(sql, contains('\r\n'), reason: 'migrations keep CRLF');
    });

    test('payments recorded on the invoice keep the total from going below them', () async {
      final doc = await post();
      await repo.recordPayment(
        partyId: 's1', amount: 100000, type: 'supplier_payment',
        reason: 'دفعة', originalId: 'inv1',
      );
      final l1 = (doc['lines'] as List).first as Map;
      await expectLater(
        repo.updatePurchase('inv1', {
          'party_id': 's1', 'reference': 'R-1',
          'lines': [lineFor('p1', 10, 7600, batchId: l1['batch_id'] as String)],
        }),
        throwsA(predicate((e) => '$e'.contains('أقل من المدفوع'))),
      );
      await expectLater(repo.voidPurchase('inv1'), throwsStateError);
    });

    test('adding a line in an edit creates a new batch on the same invoice', () async {
      final doc = await post();
      final ls = (doc['lines'] as List).cast<Map>();
      await repo.updatePurchase('inv1', {
        'party_id': 's1', 'reference': 'R-1',
        'lines': [
          lineFor('p1', 10, 7600, batchId: ls[0]['batch_id'] as String),
          lineFor('p2', 10, 8664, batchId: ls[1]['batch_id'] as String),
          {...lineFor('p1', 1, 7000), 'bonus': 0, 'batch_number': 'NEW'},
        ],
      });
      expect(stock('p1'), 13);
      expect(repo.productIndex['p1']!.batches.length, 2);
      expect(repo.documents.firstWhere((d) => d['id'] == 'inv1')['total_minor'],
          76000 + 86640 + 7000);
    });
      test('full day: buy, sell, customer return, supplier return, then edit', () async {
      final doc = await post();
      final ls = (doc['lines'] as List).cast<Map>();
      final b1 = ls[0]['batch_id'] as String, b2 = ls[1]['batch_id'] as String;
      // Sell 3 of item 1 (cash), customer returns 1 saleable.
      final sale = await repo.postSale(
        id: repo.uuid(),
        lines: [const SaleLine('p1', 3, 10000)],
        invoiceDiscount: 0, paid: 30000, method: 'cash',
      );
      await repo.postReturn(
        originalId: sale['id'] as String, lineIndex: 0, quantity: 1,
        saleable: true, reason: 'العميل رجّعها',
      );
      expect(stock('p1'), 10);
      // Return 2 units of item 2 to the supplier.
      await repo.postReturn(
        originalId: 'inv1', lineIndex: 1, quantity: 2, saleable: false,
        reason: 'كرتونة تالفة',
      );
      expect(stock('p2'), 10);
      final owed = repo.balance('s1', supplier: true);
      expect(owed, 76000 + 86640 - (86640 * 2 ~/ 12));
      // With a supplier return on the invoice, removing a line is refused...
      await expectLater(
        repo.updatePurchase('inv1', {
          'party_id': 's1', 'reference': 'R-1',
          'lines': [lineFor('p1', 10, 7600, batchId: b1)],
        }),
        throwsA(predicate((e) => '$e'.contains('مرتجع للمورد'))),
      );
      // ...but quantities can still be corrected (item 1: 10 → 8 boxes).
      await repo.updatePurchase('inv1', {
        'party_id': 's1', 'reference': 'R-1',
        'lines': [
          lineFor('p1', 8, 7600, batchId: b1),
          lineFor('p2', 10, 8664, batchId: b2),
        ],
      });
      // p1: 12 received, 2 net sold (3 − 1 returned) → now 10 received → 8 left.
      expect(stock('p1'), 8);
      expect(stock('p2'), 10);
      expect(repo.balance('s1', supplier: true), owed - 2 * 7600);
      // Sales history is untouched.
      expect(repo.documents.where((d) => d['type'] == 'sale').length, 1);
    });
});

  group('Base discount default (no hidden 20%)', () {
    Map<String, dynamic> doc(String sup, String date, double pct,
            {bool voided = false}) =>
        {
          'type': 'purchase',
          'party_id': sup,
          'invoice_date': date,
          'voided': voided,
          'lines': [
            {'product_id': 'p1', 'base_discount_pct': pct},
          ],
        };

    test('last purchase discount: same supplier first, then any', () {
      final docs = [
        doc('s1', '2026-10-01', 18),
        doc('s2', '2026-12-01', 22),
        doc('s1', '2026-12-10', 25, voided: true),
      ];
      expect(PurchaseMath.lastBaseDiscount(docs, 'p1', supplierId: 's1'), 18);
      expect(PurchaseMath.lastBaseDiscount(docs, 'p1', supplierId: 's9'), 22);
      expect(PurchaseMath.lastBaseDiscount(docs, 'p1'), 22);
      expect(PurchaseMath.lastBaseDiscount(docs, 'never'), isNull);
    });

    test('never-bought item leaves the discount empty and flagged', () {
      final p = Product({'id': 'p1', 'name': 'X', 'price_minor': 1000});
      final line = PurchaseInvoiceLineState()..selectProduct(p);
      expect(line.discountCtrl.text, isEmpty);
      expect(line.discountMissing, isTrue);
      line.selectProduct(p, lastDiscount: 21);
      expect(line.discountCtrl.text, '21');
      expect(line.discountMissing, isFalse);
    });
  });

  test('shortage report shows the real app-purchase discount, skips voided', () {
    final p = Product({'id': 'p1', 'name': 'Concor 5', 'price_minor': 1000});
    Map<String, dynamic> buy(String date, double base, {bool voided = false}) => {
          'type': 'purchase',
          'supplier_name': 'Ibn Sina',
          'invoice_date': date,
          'voided': voided,
          'lines': [
            {
              'product_id': 'p1',
              'quantity': 1,
              'unit_price_minor': 760,
              'discount_minor': 0,
              'base_discount_pct': base,
              'extra_discount_pct': 5,
            },
          ],
        };
    final rows = ShortageReport.build(
      products: [p],
      documents: [buy('2026-11-01', 20), buy('2026-12-01', 30, voided: true)],
      now: DateTime(2026, 12, 18),
    );
    expect(rows.single.line.bestDiscount, closeTo(24, 0.001));
  });
}
