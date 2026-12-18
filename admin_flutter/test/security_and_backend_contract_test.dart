import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/core/app_identity.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_importer.dart';

class _MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> data = {};

  @override
  Future<String?> read({required String key}) async => data[key];

  @override
  Future<void> write({required String key, required String value}) async {
    data[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    data.remove(key);
  }
}

Future<String> _deriveTestPinHash(String pin, List<int> salt) async =>
    base64Encode(
      await (await Pbkdf2(
            macAlgorithm: Hmac.sha256(),
            iterations: 210000,
            bits: 256,
          ).deriveKey(secretKey: SecretKey(utf8.encode(pin)), nonce: salt))
          .extractBytes(),
    );

Future<void> _seedOfflineSession(
  _MemoryKeyValueStore store, {
  required String role,
  required bool counter,
  required DateTime verifiedAt,
  DateTime? until,
  String pin = '123456',
  String userId = 'user-1',
  String pharmacyId = 'pharm-1',
}) async {
  final salt = List<int>.generate(16, (i) => i + 1);
  final hash = pin.isEmpty ? '' : await _deriveTestPinHash(pin, salt);
  await store.write(
    key: 'pharmacy-offline',
    value: jsonEncode({
      'user_id': userId,
      'pharmacy_id': pharmacyId,
      'role': role,
      'counter': counter,
      'email': 'synthetic@example.test',
      'display_name': 'Synthetic User',
      'verified_at': verifiedAt.toUtc().toIso8601String(),
      'until': (until ?? verifiedAt.add(const Duration(hours: 24)))
          .toUtc()
          .toIso8601String(),
      'pin_hash': hash,
      'salt': base64Encode(salt),
    }),
  );
}

void main() {
  group('SessionController offline unlock, PIN & 24h expiry', () {
    test('fails when no offline session is saved', () async {
      final store = _MemoryKeyValueStore();
      final session = SessionController(
        store: store,
        openDatabase: (_) async => LocalDatabase(
          NativeDatabase.memory(),
          Vault(SecretKey(List.filled(32, 1))),
        ),
        checkCounterCaches: (_, _) async {},
      );
      addTearDown(session.dispose);

      await expectLater(session.unlock('123456'), throwsStateError);
    });

    test('rejects empty PIN and wipes offline session after 5 wrong PINs', () async {
      final now = DateTime.utc(2026, 12, 2, 10, 0);
      final store = _MemoryKeyValueStore();
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: true,
        verifiedAt: now,
        pin: '654321',
      );
      final session = SessionController(
        store: store,
        clock: () => now.add(const Duration(hours: 1)),
        openDatabase: (_) async => LocalDatabase(
          NativeDatabase.memory(),
          Vault(SecretKey(List.filled(32, 2))),
        ),
        checkCounterCaches: (_, _) async {},
      );
      addTearDown(session.dispose);

      // Empty PIN is rejected
      await expectLater(session.unlock(''), throwsStateError);
      expect(store.data.containsKey('pharmacy-offline'), isTrue);

      // 4 wrong attempts keep session intact, 5th wipes it
      for (var i = 1; i <= 4; i++) {
        await expectLater(session.unlock('000000'), throwsStateError);
        expect(store.data.containsKey('pharmacy-offline'), isTrue);
        expect(store.data['pharmacy-pin-failures'], '$i');
      }
      await expectLater(session.unlock('000000'), throwsStateError);
      expect(store.data.containsKey('pharmacy-offline'), isFalse);
      expect(store.data.containsKey('pharmacy-pin-failures'), isFalse);
    });

    test('rejects expired offline window (>24h) even if until was extended', () async {
      final verifiedAt = DateTime.utc(2026, 12, 1, 8, 0);
      var clockNow = verifiedAt.add(const Duration(hours: 25));
      final store = _MemoryKeyValueStore();
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: true,
        verifiedAt: verifiedAt,
        // Even if until claims 365 days, verified_at + 24h cap enforces 24h
        until: verifiedAt.add(const Duration(days: 365)),
      );
      final session = SessionController(
        store: store,
        clock: () => clockNow,
        openDatabase: (_) async => LocalDatabase(
          NativeDatabase.memory(),
          Vault(SecretKey(List.filled(32, 3))),
        ),
        checkCounterCaches: (_, _) async {},
      );
      addTearDown(session.dispose);

      await expectLater(session.unlock('123456'), throwsStateError);
    });

    test('preserves counter=false on remote unlock and expires authorize() at 24h', () async {
      final verifiedAt = DateTime.utc(2026, 12, 1, 8, 0);
      var clockNow = verifiedAt.add(const Duration(hours: 2));
      final store = _MemoryKeyValueStore();
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: false,
        verifiedAt: verifiedAt,
      );

      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 4))),
      );
      final session = SessionController(
        store: store,
        clock: () => clockNow,
        openDatabase: (_) async => db,
        checkCounterCaches: (_, _) async {},
      );
      addTearDown(() async {
        await session.lock();
        session.dispose();
      });

      await session.unlock('123456');
      expect(session.online, isFalse);
      expect(session.repository, isNotNull);
      expect(session.repository!.counter, isFalse);
      expect(session.repository!.owner, isTrue);

      // Before 24h: authorize() succeeds
      session.authorize();

      // Advance past 24h: authorize() must fail (no 365-day bypass)
      clockNow = verifiedAt.add(const Duration(hours: 24, minutes: 1));
      expect(() => session.authorize(), throwsStateError);
    });

    test('unlocks counter=true cleanly within 24h and never extends until offline', () async {
      final verifiedAt = DateTime.utc(2026, 12, 1, 8, 0);
      final clockNow = verifiedAt.add(const Duration(hours: 12));
      final store = _MemoryKeyValueStore();
      await _seedOfflineSession(
        store,
        role: 'staff',
        counter: true,
        verifiedAt: verifiedAt,
      );

      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 5))),
      );
      final session = SessionController(
        store: store,
        clock: () => clockNow,
        openDatabase: (_) async => db,
        checkCounterCaches: (_, _) async {},
      );
      addTearDown(() async {
        await session.lock();
        session.dispose();
      });

      await session.unlock('123456');
      expect(session.repository!.counter, isTrue);
      expect(session.repository!.owner, isFalse);
      expect(
        session.authorizedUntil?.toUtc(),
        verifiedAt.add(const Duration(hours: 24)),
      );
    });

    test('rejects missing/corrupt verified_at, weak legacy PIN, and clock rollback', () async {
      final verifiedAt = DateTime.utc(2026, 12, 1, 10, 0);
      var clockNow = verifiedAt.add(const Duration(hours: 1));
      final store = _MemoryKeyValueStore();
      final session = SessionController(
        store: store,
        clock: () => clockNow,
        openDatabase: (_) async => LocalDatabase(
          NativeDatabase.memory(),
          Vault(SecretKey(List.filled(32, 11))),
        ),
        checkCounterCaches: (_, _) async {},
      );
      addTearDown(() async {
        await session.lock();
        session.dispose();
      });

      // 1. Missing verified_at must fail closed
      final salt = List<int>.generate(16, (i) => i + 1);
      final validHash = await _deriveTestPinHash('123456', salt);
      await store.write(
        key: 'pharmacy-offline',
        value: jsonEncode({
          'user_id': 'user-1',
          'pharmacy_id': 'pharm-1',
          'role': 'owner',
          'counter': true,
          'until': verifiedAt.add(const Duration(hours: 24)).toUtc().toIso8601String(),
          'pin_hash': validHash,
          'salt': base64Encode(salt),
        }),
      );
      await expectLater(session.unlock('123456'), throwsStateError);

      // 2. Unparsable verified_at must fail closed
      await store.write(
        key: 'pharmacy-offline',
        value: jsonEncode({
          'user_id': 'user-1',
          'pharmacy_id': 'pharm-1',
          'role': 'owner',
          'counter': true,
          'verified_at': 'not-a-date',
          'until': verifiedAt.add(const Duration(hours: 24)).toUtc().toIso8601String(),
          'pin_hash': validHash,
          'salt': base64Encode(salt),
        }),
      );
      await expectLater(session.unlock('123456'), throwsStateError);

      // 3. Weak legacy PIN (< 4 digits) must be rejected even if its hash is
      // stored. 4-digit quick-unlock PINs are allowed (the device wipes the
      // offline session after 5 wrong attempts).
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: true,
        verifiedAt: verifiedAt,
        pin: '123',
      );
      await expectLater(session.unlock('123'), throwsStateError);

      // 4. Clock rolled back before verified_at - 5m is rejected
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: true,
        verifiedAt: verifiedAt,
        pin: '123456',
      );
      clockNow = verifiedAt.subtract(const Duration(minutes: 6));
      await expectLater(session.unlock('123456'), throwsStateError);

      // 5. Unlock succeeds at +1h (advancing HWM), then fails on rollback before HWM
      clockNow = verifiedAt.add(const Duration(hours: 1));
      await session.unlock('123456');

      // Clock rollback while unlocked triggers authorize() failure
      clockNow = verifiedAt.add(const Duration(minutes: 50));
      expect(() => session.authorize(), throwsStateError);

      // Re-unlock at rolled-back time (< HWM - 5m) is rejected too
      await expectLater(session.unlock('123456'), throwsStateError);
    });

    test('releaseCounter syncs p_pending=0 and deletes offline session before release RPC', () async {
      final verifiedAt = DateTime.utc(2026, 12, 1, 10, 0);
      final clockNow = verifiedAt.add(const Duration(hours: 1));
      final store = _MemoryKeyValueStore();
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: true,
        verifiedAt: verifiedAt,
        pin: '123456',
      );

      final rpcCalls = <({String fn, Map<String, dynamic> params})>[];
      var offlineExistsDuringRelease = true;

      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 12))),
      );
      final session = SessionController(
        store: store,
        clock: () => clockNow,
        openDatabase: (_) async => db,
        checkCounterCaches: (_, _) async {},
        rpc: (fn, params) async {
          rpcCalls.add((fn: fn, params: params));
          if (fn == 'pharmacy_release_counter') {
            offlineExistsDuringRelease = store.data.containsKey('pharmacy-offline');
            throw Exception('Simulated network drop after server commit');
          }
          return {'ok': true};
        },
      );
      addTearDown(() async {
        await session.lock();
        session.dispose();
      });

      await session.unlock('123456');
      await db.put('product', {
        'id': 'p-rel-1',
        'name': 'Pending Before Release',
        'price_minor': 100,
        'pack_units': 1,
        'batches': [
          {
            'id': 'b-rel-1',
            'batch_number': 'BN-REL',
            'quantity': 5,
            'expiry_date': '2028-01-01',
            'cost_minor': 50,
          },
        ],
        'version': 1,
      });
      await session.repository!.reload();
      await session.repository!.postSale(
        id: 'sale-rel-1',
        lines: [const SaleLine('p-rel-1', 1, 100)],
        invoiceDiscount: 0,
        paid: 100,
        method: 'cash',
      );

      await expectLater(session.releaseCounter(), throwsException);

      expect(offlineExistsDuringRelease, isFalse);
      expect(store.data.containsKey('pharmacy-offline'), isFalse);
      expect(
        rpcCalls.map((c) => c.fn).toList(),
        ['pharmacy_apply', 'pharmacy_access', 'pharmacy_release_counter'],
      );
      expect(rpcCalls[1].params['p_pending'], 0);

      // Subsequent offline unlock on the old counter fails cleanly
      await expectLater(session.unlock('123456'), throwsStateError);
    });

    test('releaseCounter blocks when outbox contains attention conflict before touching server or offline grant', () async {
      final verifiedAt = DateTime.utc(2026, 12, 1, 10, 0);
      final store = _MemoryKeyValueStore();
      await _seedOfflineSession(
        store,
        role: 'owner',
        counter: true,
        verifiedAt: verifiedAt,
        pin: '123456',
      );

      final rpcCalls = <String>[];
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 13))),
      );
      final session = SessionController(
        store: store,
        clock: () => verifiedAt.add(const Duration(hours: 1)),
        openDatabase: (_) async => db,
        checkCounterCaches: (_, _) async {},
        rpc: (fn, params) async {
          rpcCalls.add(fn);
          return {'ok': true};
        },
      );
      addTearDown(() async {
        await session.lock();
        session.dispose();
      });

      await session.unlock('123456');
      await db.put('product', {
        'id': 'p-att-1',
        'name': 'Conflicted Item',
        'price_minor': 100,
        'pack_units': 1,
        'batches': [
          {
            'id': 'b-att-1',
            'batch_number': 'BN-ATT',
            'quantity': 5,
            'expiry_date': '2028-01-01',
            'cost_minor': 50,
          },
        ],
        'version': 1,
      });
      await session.repository!.reload();
      await session.repository!.postSale(
        id: 'sale-att-1',
        lines: [const SaleLine('p-att-1', 1, 100)],
        invoiceDiscount: 0,
        paid: 100,
        method: 'cash',
      );
      final cmdId = (await db.queue()).single['id'] as String;
      await db.state(cmdId, 'attention', 'Version conflict');

      await expectLater(session.releaseCounter(), throwsStateError);
      expect(rpcCalls, isEmpty);
      expect(store.data.containsKey('pharmacy-offline'), isTrue);
    });
  });

  group('Counter vs non-counter & role enforcement', () {
    test('non-counter owner can manage catalog/drafts online but cannot do physical stock ops', () async {
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 6))),
      );
      final remoteOwner = PharmacyRepository(
        db,
        actorId: 'owner-1',
        deviceId: 'remote-tablet',
        counter: false,
        owner: true,
        administrativeOnline: () => true,
        clock: () => DateTime.utc(2026, 12, 2, 12, 0),
      );
      addTearDown(() async {
        await db.close();
        remoteOwner.dispose();
      });

      // Seed existing product with verified batch via db as if synced
      await db.put('product', {
        'id': 'prod-1',
        'name': 'Synthetic Med',
        'price_minor': 500,
        'pack_units': 10,
        'batches': [
          {
            'id': 'b-1',
            'batch_number': 'BN1',
            'quantity': 20,
            'expiry_date': '2028-01-01',
            'cost_minor': 300,
          },
        ],
        'version': 1,
      });
      await remoteOwner.reload();

      // Allowed remote owner actions: catalog, supplier, purchase draft, shortage draft
      await remoteOwner.saveProduct({
        'id': 'prod-2',
        'name': 'Remote Catalog Med',
        'price_minor': 250,
        'pack_units': 1,
      });
      await remoteOwner.saveSupplier({'id': 'sup-1', 'name': 'Synthetic Supplier'});
      await remoteOwner.saveDraft({
        'id': 'draft-pur-1',
        'type': 'purchase',
        'party_id': 'sup-1',
        'reference': 'PO-100',
        'lines': [
          {
            'product_id': 'prod-1',
            'quantity': 5,
            'unit_price_minor': 300,
            'discount_minor': 0,
            'bonus': 0,
          },
        ],
      });
      await remoteOwner.saveDraft({
        'id': 'draft-short-1',
        'type': 'shortage_request',
        'name': 'Remote Catalog Med',
        'requested': 3,
      });
      expect(remoteOwner.products.length, 2);
      expect(remoteOwner.drafts.length, 2);

      // Rejected physical stock operations on non-counter device
      await expectLater(
        remoteOwner.postSale(
          id: 'sale-remote-1',
          lines: [const SaleLine('prod-1', 1, 500)],
          invoiceDiscount: 0,
          paid: 500,
          method: 'cash',
        ),
        throwsStateError,
      );
      await expectLater(
        remoteOwner.receivePurchase({
          'id': 'pur-remote-1',
          'party_id': 'sup-1',
          'reference': 'INV-1',
          'lines': [
            {
              'product_id': 'prod-1',
              'quantity': 1,
              'unit_price_minor': 300,
              'batch_number': 'B2',
              'expiry_date': '2028-01-01',
            },
          ],
        }),
        throwsStateError,
      );
      await expectLater(
        remoteOwner.receiveStock(
          id: 'rec-remote-1',
          productId: 'prod-1',
          quantity: 1,
          unitSize: 1,
          expiry: '2028-01-01',
        ),
        throwsStateError,
      );
      await expectLater(
        remoteOwner.countStock('prod-1', 'b-1', 15, 'Count check'),
        throwsStateError,
      );
      await expectLater(
        remoteOwner.reconcile(1000, 1000, 'End of day'),
        throwsStateError,
      );
      await expectLater(
        remoteOwner.importPharmaflyBatch(
          [],
          importType: 'items',
          fileName: 'items.csv',
        ),
        throwsStateError,
      );
    });

    test('non-counter staff device can log shortage drafts but cannot dispense or manage catalog', () async {
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 7))),
      );
      final remoteStaff = PharmacyRepository(
        db,
        actorId: 'staff-1',
        deviceId: 'staff-phone',
        counter: false,
        owner: false,
        clock: () => DateTime.utc(2026, 12, 2, 12, 0),
      );
      addTearDown(() async {
        await db.close();
        remoteStaff.dispose();
      });

      await db.put('product', {
        'id': 'prod-1',
        'name': 'Cached Med',
        'price_minor': 100,
        'pack_units': 1,
        'batches': [
          {'id': 'b-1', 'quantity': 10, 'expiry_date': '2028-01-01'},
        ],
        'version': 1,
      });
      await remoteStaff.reload();

      await remoteStaff.saveDraft({
        'id': 'short-1',
        'type': 'shortage_request',
        'name': 'Cached Med',
        'requested': 2,
      });
      expect(remoteStaff.drafts.length, 1);

      await expectLater(
        remoteStaff.postSale(
          id: 'sale-1',
          lines: [const SaleLine('prod-1', 1, 100)],
          invoiceDiscount: 0,
          paid: 100,
          method: 'cash',
        ),
        throwsStateError,
      );
      await expectLater(
        remoteStaff.recordPayment(
          partyId: 'cust-1',
          amount: 100,
          type: 'customer_payment',
          reason: 'Collection',
        ),
        throwsStateError,
      );
      await expectLater(
        remoteStaff.saveProduct({
          'id': 'prod-x',
          'name': 'Forbidden',
          'price_minor': 100,
          'pack_units': 1,
        }),
        throwsStateError,
      );
      await expectLater(
        remoteStaff.backup('long backup password 123'),
        throwsStateError,
      );
    });
  });

  group('Offline checkout persistence, outbox conflict & restore', () {
    test('attention outbox record blocks snapshot overwrite and backup restores to empty DB only', () async {
      final dir = await Directory.systemTemp.createTemp('pharmacy-contract-');
      final vault = Vault(SecretKey(List.filled(32, 8)));
      var db = LocalDatabase(NativeDatabase(File('${dir.path}/counter.sqlite')), vault);
      var repo = PharmacyRepository(
        db,
        actorId: 'owner-1',
        deviceId: 'win-counter',
        counter: true,
        owner: true,
        clock: () => DateTime.utc(2026, 12, 2, 12, 0),
      );
      addTearDown(() async {
        await db.close();
        repo.dispose();
        await dir.delete(recursive: true);
      });

      await repo.saveProduct({
        'id': 'p-1',
        'name': 'Synthetic Item',
        'price_minor': 200,
        'pack_units': 1,
      });
      await repo.receiveStock(
        id: repo.uuid(),
        productId: 'p-1',
        quantity: 10,
        unitSize: 1,
        expiry: '2028-06-30',
        unitCost: 100,
      );
      await repo.postSale(
        id: 'sale-1',
        lines: [const SaleLine('p-1', 3, 200)],
        invoiceDiscount: 0,
        paid: 600,
        method: 'cash',
      );
      expect(repo.products.single.stock, 7);

      // Reopen database and verify retry idempotency + changed-payload rejection
      await db.close();
      repo.dispose();
      db = LocalDatabase(NativeDatabase(File('${dir.path}/counter.sqlite')), vault);
      repo = PharmacyRepository(
        db,
        actorId: 'owner-1',
        deviceId: 'win-counter',
        counter: true,
        owner: true,
        clock: () => DateTime.utc(2026, 12, 2, 12, 5),
      );
      await repo.reload();
      await repo.postSale(
        id: 'sale-1',
        lines: [const SaleLine('p-1', 3, 200)],
        invoiceDiscount: 0,
        paid: 600,
        method: 'cash',
      );
      expect(repo.products.single.stock, 7);
      await expectLater(
        repo.postSale(
          id: 'sale-1',
          lines: [const SaleLine('p-1', 4, 200)],
          invoiceDiscount: 0,
          paid: 800,
          method: 'cash',
        ),
        throwsStateError,
      );

      // Mark earliest outbox row as attention; mergeSnapshot must protect p-1
      await db.state('sale-1', 'attention', 'Version conflict');
      await repo.mergeSnapshot([
        {
          'kind': 'product',
          'body': {
            ...repo.products.single.data,
            'batches': [],
            'version': 99,
          },
        },
      ], DateTime.utc(2026, 12, 2, 12, 10).toIso8601String());
      expect(repo.products.single.stock, 7);

      // Backup & restore into empty DB succeeds, non-empty DB rejects restore
      final backupBytes = await repo.backup('StrongRecoveryPassword123!');
      await expectLater(
        repo.restore(backupBytes, 'StrongRecoveryPassword123!'),
        throwsStateError,
      );

      final emptyDb = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 9))),
      );
      final restoredRepo = PharmacyRepository(
        emptyDb,
        actorId: 'owner-1',
        deviceId: 'win-counter-2',
        counter: true,
        owner: true,
      );
      addTearDown(() async {
        await emptyDb.close();
        restoredRepo.dispose();
      });
      await restoredRepo.restore(backupBytes, 'StrongRecoveryPassword123!');
      expect(restoredRepo.products.single.stock, 7);
      expect(restoredRepo.queue.length, repo.queue.length);
    });
  });

  group('Pharmafly synthetic import edge cases', () {
    test('handles Arabic numerals, negative stock clamp, invalid prices, missing keys, duplicates & re-import', () async {
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 10))),
      );
      final repo = PharmacyRepository(
        db,
        actorId: 'owner-1',
        deviceId: 'win-counter',
        counter: true,
        owner: true,
        clock: () => DateTime.utc(2026, 12, 2, 12, 0),
      );
      addTearDown(() async {
        await db.close();
        repo.dispose();
      });

      final csvBytes = Uint8List.fromList(utf8.encode(
        'كود,اسم الصنف,سعر البيع,عدد الاجزاء,الرصيد الحالى\n'
        '2001,PANADOL SYNTH,١٢٥,١٠,٣:٢\n'
        '2001,PANADOL SYNTH UPDATED,130,10,4:0\n'
        '2002,NEG STOCK ITEM,50,5,-2:0\n'
        '2003,BAD PRICE ITEM,-10,5,1:0\n'
        ',MISSING CODE ITEM,25,1,1:0\n',
      ));

      final res1 = await PharmaflyImporter.importFile(
        fileName: 'synthetic_items.csv',
        bytes: csvBytes,
        repo: repo,
      );

      // 2001 deduplicated within file -> 1 imported; 2002 clamped to 0 stock -> 1 imported; 2003 + missing code -> 2 errors
      expect(res1.importedCount, 2);
      expect(res1.errors.length, 2);
      expect(repo.products.length, 2);

      final item2001 = repo.products.firstWhere((p) => p.sourceCode == '2001');
      expect(item2001.name, 'PANADOL SYNTH UPDATED');
      expect(item2001.priceFor(10), 13000);
      expect(item2001.stock, 40);

      final item2002 = repo.products.firstWhere((p) => p.sourceCode == '2002');
      expect(item2002.stock, 0);

      // Safe re-import updates without duplicating
      final res2 = await PharmaflyImporter.importFile(
        fileName: 'synthetic_items.csv',
        bytes: csvBytes,
        repo: repo,
      );
      expect(res2.importedCount, 0);
      expect(res2.updatedCount, 2);
      expect(repo.products.length, 2);
    });
  });

  group('SQL security hardening migration contract', () {
    test('hardening migration, combined SQL, and verification script enforce owner MFA, locks & legacy lockdown', () async {
      final migrationFile = File(
        '../supabase/migrations/20261202000000_security_hardening_mfa_counter_and_legacy_lockdown.sql',
      );
      final combinedFile = File('../supabase/all_migrations_combined.sql');
      final verifyFile = File('../supabase/verify_security_hardening.sql');

      expect(await migrationFile.exists(), isTrue);
      expect(await combinedFile.exists(), isTrue);
      expect(await verifyFile.exists(), isTrue);

      final sql = await migrationFile.readAsString();
      final combined = await combinedFile.readAsString();
      final verifySql = await verifyFile.readAsString();

      expect(
        combined,
        contains('20261202000000_security_hardening_mfa_counter_and_legacy_lockdown.sql'),
      );
      expect(sql, contains("coalesce(auth.jwt()->>'aal', '') <> 'aal2'"));
      expect(sql, contains('one_pharmacy_counter'));
      expect(sql, contains('false, true'));
      expect(sql, contains("'counter', d.counter"));
      expect(sql, isNot(contains('pharmacy_private.member(false)')));
      expect(sql, contains('pharmacy_private.release_counter'));
      expect(sql, contains('pharmacy_private.claim_counter'));
      expect(sql, contains('revoke all on public.%I from public, anon, authenticated'));
      expect(sql, contains('alter publication supabase_realtime drop table public.%I'));
      expect(sql, contains("update storage.buckets set public = false where id = 'prescriptions'"));

      // Upgrade cleanup fails loudly when multiple active counters have pending_count > 0
      // and prefers pending_count > 0 in the ranked CTE.
      expect(sql, contains('while multiple active counters have pending_count > 0'));
      expect(sql, contains('case when pending_count > 0 then 0 else 1 end asc'));

      // pharmacy_private.access acquires pharmacy lock, uses FOR UPDATE, and RETURNING * INTO d
      final accessStart = sql.indexOf('create or replace function pharmacy_private.access(');
      final releaseStart = sql.indexOf('create or replace function pharmacy_private.release_counter(');
      final accessBody = sql.substring(accessStart, releaseStart);
      expect(accessBody, contains('pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0))'));
      expect(accessBody, contains('for update;'));
      expect(accessBody, contains('returning * into d;'));

      // pharmacy_private.apply acquires pg_advisory_xact_lock BEFORE reading pharmacy_private.devices FOR SHARE
      final applyStart = sql.indexOf('create or replace function pharmacy_private.apply(');
      final usageStart = sql.indexOf('create or replace function pharmacy_private.usage(');
      final applyBody = sql.substring(applyStart, usageStart);
      final lockIdx = applyBody.indexOf('pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0))');
      final deviceSelectIdx = applyBody.indexOf('from pharmacy_private.devices');
      expect(lockIdx, greaterThan(0));
      expect(deviceSelectIdx, greaterThan(lockIdx));
      expect(applyBody, contains('for share;'));

      // Combined SQL includes the same hardening fixes
      expect(combined, contains('while multiple active counters have pending_count > 0'));
      expect(combined, contains('returning * into d;'));
      expect(combined, contains('for share;'));

      // Verification script covers all owner-run live checks
      expect(verifySql, contains('pharmacy_private.devices'));
      expect(verifySql, contains('pending_count <> 0'));
      expect(verifySql, contains('role_table_grants'));
      expect(verifySql, contains('supabase_realtime'));
      expect(verifySql, contains("schemaname = 'storage' and tablename = 'objects'"));
    });
  });
}
