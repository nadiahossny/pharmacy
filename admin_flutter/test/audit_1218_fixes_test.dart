import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';

void main() {
  test('walk-in return is cash out of the drawer; account return is not',
      () async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 9))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'counter',
      counter: true,
      owner: true,
    );
    await repo.saveProduct({
      'id': 'p',
      'name': 'PANADOL 500MG 24TAB',
      'pack_units': 1,
      'price_minor': 5000,
    });
    await repo.receiveStock(
      id: repo.uuid(),
      productId: 'p',
      quantity: 10,
      unitSize: 1,
      expiry: '2030-01-31',
    );
    final walkIn = await repo.postSale(
      id: repo.uuid(),
      lines: [SaleLine('p', 2, 5000)],
      invoiceDiscount: 0,
      paid: 10000,
      method: 'cash',
    );
    final account = await repo.postSale(
      id: repo.uuid(),
      lines: [SaleLine('p', 1, 5000)],
      invoiceDiscount: 0,
      paid: 0,
      method: 'deferred',
      customerId: '01000000000',
      customerName: 'Ahmed',
    );
    expect(repo.cashNet(repo.documents), 10000);

    await repo.postReturn(
      originalId: walkIn['id'] as String,
      lineIndex: 0,
      quantity: 1,
      saleable: true,
      reason: 'wrong item',
    );
    expect(repo.cashNet(repo.documents), 5000,
        reason: 'walk-in customer got 50 EGP back from the drawer');

    await repo.postReturn(
      originalId: account['id'] as String,
      lineIndex: 0,
      quantity: 1,
      saleable: true,
      reason: 'not needed',
    );
    expect(repo.cashNet(repo.documents), 5000,
        reason: 'account return lowers the balance, no cash moves');
    expect(repo.balance('01000000000', supplier: false), 0);

    repo.dispose();
    await db.close();
  });

  test('a mistyped number shows a clear Arabic message', () {
    final text = userErrorText(const FormatException('Invalid radix-10 number'));
    expect(text, contains('رقم'));
    expect(text, isNot(contains('radix')));
    expect(userErrorText(ArgumentError('اكتب عدد صحيح')), 'اكتب عدد صحيح');
  });
}
