import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// With ~22k catalog items, a full decrypt on every 30-second sync and after
/// every sale made the app lag. Reloads must re-read only what changed and
/// keep the product list's identity when no product changed.
void main() {
  Future<(LocalDatabase, PharmacyRepository)> open() async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 7))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'mgr-1',
      actorEmail: 'manager@pharmacy.com',
      actorName: 'Manager',
      deviceId: 'dev-1',
      counter: true,
      owner: true,
      clock: () => DateTime(2026, 12, 12, 10),
    );
    return (db, repo);
  }

  Map<String, dynamic> product(String id, String name) => {
    'id': id,
    'name': name,
    'version': 1,
    'price_minor': 1000,
    'batches': <Map<String, dynamic>>[],
  };

  test('quiet reload keeps the same product list', () async {
    final (db, repo) = await open();
    for (var i = 0; i < 50; i++) {
      await db.put('product', product('p$i', 'Item $i'));
    }
    await repo.reload();
    expect(repo.products, hasLength(50));
    final before = repo.products;
    await db.put('meta', {'id': 'sync-meta', 'at': '2026-12-12T10:00:00Z'});
    await repo.reload();
    expect(identical(repo.products, before), isTrue);
    await db.close();
  });

  test('changed, added and removed products are patched in place', () async {
    final (db, repo) = await open();
    for (var i = 0; i < 5; i++) {
      await db.put('product', product('p$i', 'Item $i'));
    }
    await repo.reload();
    await db.put('product', product('p2', 'Renamed'));
    await db.put('product', product('p9', 'New'));
    await db.remove('product', 'p0');
    await repo.reload();
    expect(repo.products.map((p) => p.id), ['p1', 'p2', 'p3', 'p4', 'p9']);
    expect(repo.productIndex['p2']!.name, 'Renamed');
    expect(repo.productIndex.containsKey('p0'), isFalse);
    await db.close();
  });

  test('a rolled back write forces a full, correct reload', () async {
    final (db, repo) = await open();
    await db.put('product', product('p1', 'Kept'));
    await repo.reload();
    await expectLater(
      db.transaction(() async {
        await db.put('product', product('p1', 'Lost'));
        await db.enqueue({'id': 'c1', 'changes': []});
        throw StateError('boom');
      }),
      throwsStateError,
    );
    await repo.reload();
    expect(repo.productIndex['p1']!.name, 'Kept');
    expect(await db.queue(), isEmpty);
    await db.close();
  });

  test('a new repository on the same database reads everything', () async {
    final (db, repo) = await open();
    await db.put('product', product('p1', 'One'));
    await repo.reload();
    final again = PharmacyRepository(
      db,
      actorId: 'mgr-1',
      actorEmail: 'manager@pharmacy.com',
      actorName: 'Manager',
      deviceId: 'dev-1',
      counter: true,
      owner: true,
    );
    await again.reload();
    expect(again.products.map((p) => p.id), ['p1']);
    await db.close();
  });
}
