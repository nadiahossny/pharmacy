// Manual purchase invoice (bonus, line + invoice discount, expiry, partial
// payment) and stock count / adjustment, on the encrypted local ledger.
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';

void main() {
  late Directory dir;
  late LocalDatabase db;
  late PharmacyRepository repo;
  final now = DateTime(2026, 12, 13, 12);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pharmacy-pc-');
    db = LocalDatabase(NativeDatabase(File('${dir.path}/t.sqlite')),
        Vault(SecretKey(List.filled(32, 4))));
    repo = PharmacyRepository(db,
        actorId: 'owner', deviceId: 'counter', counter: true, owner: true,
        clock: () => now);
    await repo.reload();
    await repo.saveProduct({
      'id': 'p1', 'name': 'AUGMENTIN 1G 14TAB', 'price_minor': 10500,
      'pack_units': 1,
    });
    await repo.saveSupplier({'id': 's1', 'name': 'ابن سينا'});
  });
  tearDown(() async {
    repo.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });

  int stock() => repo.productIndex['p1']!.stock;

  test('purchase: bonus adds stock, discounts and supplier balance add up', () async {
    final q0 = (await db.queue()).length;
    final draft = {
      'id': repo.uuid(),
      'party_id': 's1',
      'reference': 'INV-100',
      'discount_minor': 1000, // 10 EGP on the whole invoice
      'paid_minor': 20000,
      'lines': [
        {
          'product_id': 'p1', 'quantity': 10, 'bonus': 2,
          'unit_price_minor': 8000, 'discount_minor': 500,
          'batch_number': 'B1', 'expiry_date': '2028-06-30',
        },
      ],
    };
    await repo.receivePurchase(draft);
    expect(stock(), 12, reason: '10 bought + 2 bonus');
    final doc = repo.documents.firstWhere((d) => d['type'] == 'purchase');
    // ignore: avoid_print
    print('PURCHASE total=${doc['total_minor']} paid=${doc['paid_minor']} '
        'supplierBalance=${repo.balance('s1', supplier: true)}');
    expect(doc['total_minor'], 10 * 8000 - 500 - 1000);
    expect(repo.balance('s1', supplier: true).abs(), 10 * 8000 - 500 - 1000 - 20000,
        reason: 'what we still owe the supplier');
    final batch = repo.productIndex['p1']!.batches.single;
    expect(batch['expiry_date'], '2028-06-30');
    expect((await db.queue()).length, greaterThan(q0), reason: 'queued for sync');

    // Same invoice saved twice (double click / retry) is ignored.
    await repo.receivePurchase(draft);
    expect(stock(), 12);
    // A missing supplier or reference is refused with an Arabic message.
    await expectLater(
      repo.receivePurchase({...draft, 'id': repo.uuid(), 'reference': ' '}),
      throwsA(isA<ArgumentError>()),
    );
    // Survives an app restart (encrypted local DB).
    repo.dispose();
    await db.close();
    db = LocalDatabase(NativeDatabase(File('${dir.path}/t.sqlite')),
        Vault(SecretKey(List.filled(32, 4))));
    repo = PharmacyRepository(db,
        actorId: 'owner', deviceId: 'counter', counter: true, owner: true,
        clock: () => now);
    await repo.reload();
    expect(stock(), 12);
  });

  test('stock count: difference posts an adjustment with reason; never negative', () async {
    await repo.receivePurchase({
      'id': repo.uuid(), 'party_id': 's1', 'reference': 'INV-1',
      'discount_minor': 0, 'paid_minor': 0,
      'lines': [
        {'product_id': 'p1', 'quantity': 10, 'bonus': 0, 'unit_price_minor': 8000,
         'discount_minor': 0, 'batch_number': 'B1', 'expiry_date': '2028-06-30'},
      ],
    });
    final batchId = repo.productIndex['p1']!.batches.single['id'] as String;
    final q0 = (await db.queue()).length;
    await repo.countStock('p1', batchId, 7, 'جرد آخر الشهر');
    expect(stock(), 7);
    final adj = repo.documents.firstWhere((d) => d['type'] == 'stock_adjustment');
    expect(adj['before_quantity'], 10);
    expect(adj['counted_quantity'], 7);
    expect(adj['reason'], 'جرد آخر الشهر');
    expect((await db.queue()).length, greaterThan(q0));
    await expectLater(repo.countStock('p1', batchId, -1, 'غلط'), throwsA(anything));
    await expectLater(repo.countStock('p1', batchId, 5, '  '), throwsA(anything));
    expect(stock(), 7);
  });
}
