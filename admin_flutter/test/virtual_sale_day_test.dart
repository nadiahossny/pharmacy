// Virtual pharmacy day on the sandbox ledger: a multi-line sale with an
// invoice discount, a strip sale, a zero-stock override, an undated item,
// a blocked expired item, then a partial saleable return. Checks stock,
// the sync outbox and money totals after every step.
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/sandbox_seed.dart';

void main() {
  late Directory dir;
  late LocalDatabase db;
  late PharmacyRepository repo;
  final now = DateTime(2026, 12, 12, 10);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pharmacy-day-');
    db = LocalDatabase(
      NativeDatabase(File('${dir.path}/t.sqlite')),
      Vault(SecretKey(List.filled(32, 7))),
    );
    repo = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'counter',
      counter: true,
      owner: true,
      clock: () => now,
    );
    await repo.reload();
    await SandboxSeed.seed(repo, now: now);
  });
  tearDown(() async {
    SupabaseService.instance.repository = null;
    repo.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });

  int stock(String id) => repo.productIndex[id]!.stock;

  test('virtual sale day keeps stock, outbox and money consistent', () async {
    final s0 = {
      for (final id in ['sbx-panadol-extra', 'sbx-concor', 'sbx-rivo', 'sbx-voltaren', 'sbx-cetal-syrup'])
        id: stock(id),
    };
    final q0 = (await db.queue()).length;

    // 1) Two boxes of Panadol + one strip of Concor, 5 EGP invoice discount.
    final pack = repo.productIndex['sbx-panadol-extra']!.pack;
    final sale = await repo.postSale(
      id: repo.uuid(),
      lines: [
        SaleLine('sbx-panadol-extra', 2, 6000, unitSize: pack),
        SaleLine('sbx-concor', 1, 3300, unitSize: 10),
      ],
      invoiceDiscount: 500,
      paid: 2 * 6000 + 3300 - 500,
      method: 'cash',
    );
    expect(sale['total_minor'], 2 * 6000 + 3300 - 500);
    expect(sale['remaining_minor'], 0);
    final lines = (sale['lines'] as List).cast<Map>();
    expect(lines.fold<int>(0, (a, l) => a + (l['invoice_discount_minor'] as int)), 500,
        reason: 'invoice discount is fully allocated to lines');
    expect(lines.fold<int>(0, (a, l) => a + (l['net_minor'] as int)), sale['total_minor']);
    expect(stock('sbx-panadol-extra'), s0['sbx-panadol-extra']! - 2 * pack);
    expect(stock('sbx-concor'), s0['sbx-concor']! - 10);
    expect((await db.queue()).length, greaterThan(q0),
        reason: 'the sale must be queued for cloud sync');

    // Same id again = idempotent retry, no double deduction.
    final again = await repo.postSale(
      id: sale['id'] as String,
      lines: [
        SaleLine('sbx-panadol-extra', 2, 6000, unitSize: pack),
        SaleLine('sbx-concor', 1, 3300, unitSize: 10),
      ],
      invoiceDiscount: 500,
      paid: 2 * 6000 + 3300 - 500,
      method: 'cash',
    );
    expect(again['id'], sale['id']);
    expect(stock('sbx-panadol-extra'), s0['sbx-panadol-extra']! - 2 * pack);

    // 2) Undated stock sells; expired is blocked; zero stock needs override.
    await repo.postSale(
      id: repo.uuid(),
      lines: const [SaleLine('sbx-rivo', 1, 100)],
      invoiceDiscount: 0, paid: 100, method: 'cash',
    );
    expect(stock('sbx-rivo'), s0['sbx-rivo']! - 1);
    await expectLater(
      repo.postSale(
        id: repo.uuid(),
        lines: const [SaleLine('sbx-cetal-syrup', 1, 100)],
        invoiceDiscount: 0, paid: 100, method: 'cash',
      ),
      throwsA(anything),
    );
    expect(stock('sbx-cetal-syrup'), s0['sbx-cetal-syrup']);
    await repo.postSale(
      id: repo.uuid(),
      lines: const [SaleLine('sbx-voltaren', 1, 270, overrideStock: true)],
      invoiceDiscount: 0, paid: 270, method: 'cash',
    );

    // 3) Customer returns one Panadol box (saleable) -> stock comes back.
    final ret = await repo.postReturn(
      originalId: sale['id'] as String,
      lineIndex: 0,
      quantity: pack, // repository takes base units; the form multiplies
      saleable: true,
      reason: 'العميل رجّع علبة',
    );
    expect(ret, isNotNull);
    expect(stock('sbx-panadol-extra'), s0['sbx-panadol-extra']! - pack);

    // Returning more than was sold must fail.
    await expectLater(
      repo.postReturn(
        originalId: sale['id'] as String,
        lineIndex: 0,
        quantity: 2 * pack,
        saleable: true,
        reason: 'كتير',
      ),
      throwsA(anything),
    );
    expect(stock('sbx-panadol-extra'), s0['sbx-panadol-extra']! - pack);
  });
}
