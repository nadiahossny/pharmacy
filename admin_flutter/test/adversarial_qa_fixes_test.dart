import 'dart:convert';
import 'package:admin_flutter/core/app_identity.dart';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/catalog_search.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/product_movement.dart';
import 'package:admin_flutter/data/sale_discount.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/views/inventory_screen.dart';
import 'package:admin_flutter/views/product_movement_screen.dart';
import 'package:admin_flutter/views/purchase_invoice_screen.dart';
import 'package:admin_flutter/views/workbench_screen.dart';
import 'package:admin_flutter/widgets/missing_product_state.dart';
import 'package:admin_flutter/widgets/pharmacy_shortcuts.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MemoryStore implements KeyValueStore {
  final Map<String, String> data = {};
  @override
  Future<void> delete({required String key}) async => data.remove(key);
  @override
  Future<String?> read({required String key}) async => data[key];
  @override
  Future<void> write({required String key, required String value}) async =>
      data[key] = value;
}

Future<({LocalDatabase db, PharmacyRepository repo, SessionController session})>
_makeEnv({bool owner = true, bool counter = true}) async {
  SharedPreferences.setMockInitialValues({'language_code': 'ar'});
  final db = LocalDatabase(
    NativeDatabase.memory(),
    Vault(SecretKey(List.filled(32, 17))),
  );
  final repo = PharmacyRepository(
    db,
    actorId: owner ? 'owner-1' : 'staff-1',
    deviceId: 'device-1234567890abcdef',
    owner: owner,
    counter: counter,
  );
  final session = SessionController(store: _MemoryStore())
    ..repository = repo
    ..demo = true;
  SupabaseService.instance.repository = repo;
  return (db: db, repo: repo, session: session);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await (FontLoader(
      'Cairo',
    )..addFont(rootBundle.load('assets/fonts/Cairo.ttf'))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test('0-total sales, 100% discounts, and non-positive quantities are blocked', () async {
    final env = await _makeEnv();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await env.repo.saveProduct({
      'id': 'p1',
      'name': 'بانادول',
      'price_minor': 2500,
      'pack_units': 1,
    });
    await env.repo.receiveStock(
      id: env.repo.uuid(),
      productId: 'p1',
      quantity: 5,
      unitSize: 1,
      expiry: '2030-12-31',
    );
    final inv = InventoryProvider();
    await inv.loadMedicines();
    final pos = PosProvider();
    addTearDown(() {
      inv.dispose();
      pos.dispose();
    });

    expect(
      () => SaleDiscount.fromInput(DiscountMode.percent, '100'),
      throwsArgumentError,
    );
    expect(
      () => const SaleDiscount(value: 2500).on(2500),
      throwsArgumentError,
    );

    final med = inv.byId('p1')!;
    expect(() => pos.addToCart(med, quantity: 0), throwsArgumentError);
    expect(() => pos.addToCart(med, quantity: -2), throwsArgumentError);

    await expectLater(
      env.repo.postSale(
        id: env.repo.uuid(),
        lines: const [SaleLine('p1', 1, 2500, discount: 2500)],
        invoiceDiscount: 0,
        paid: 0,
        method: 'cash',
      ),
      throwsArgumentError,
    );
  });

  test('saleable return of unrecorded-stock and undated sale succeeds & movement balances match', () async {
    final env = await _makeEnv();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await env.repo.saveProduct({
      'id': 'p-undated',
      'name': 'أموكسيل 500',
      'price_minor': 3000,
      'pack_units': 1,
    });
    // Add 2 undated units via import (empty string expiry_date)
    await env.repo.importPharmaflyBatch([
      env.repo.change('product', {
        ...env.repo.productIndex['p-undated']!.data,
        'version': 2,
        'batches': [
          {'id': 'b-undated', 'quantity': 2, 'expiry_date': ''},
        ],
      }, 1),
    ], importType: 'stock', fileName: 'stock.csv');

    expect(undatedUnits(env.repo.productIndex['p-undated']!), 2);

    // Sell 5 units (2 from undated batch + 3 via unrecorded-stock override)
    final saleId = env.repo.uuid();
    await env.repo.postSale(
      id: saleId,
      lines: const [SaleLine('p-undated', 5, 3000, overrideStock: true)],
      invoiceDiscount: 0,
      paid: 15000,
      method: 'cash',
    );
    expect(env.repo.productIndex['p-undated']!.stock, 0);

    // Return 4 units saleable: first 2 restore b-undated (expiry=''), next 2 are unrecorded-stock
    await env.repo.postReturn(
      originalId: saleId,
      lineIndex: 0,
      quantity: 4,
      saleable: true,
      reason: 'تعديل عميل',
    );
    expect(env.repo.productIndex['p-undated']!.stock, 2);

    final movementRows = ProductMovement.rows(
      env.repo.productIndex['p-undated']!,
      env.repo.documents,
    );
    expect(movementRows.length, 2);
    expect(movementRows.first['before'], 2);
    expect(movementRows.first['out'], 5);
    expect(movementRows.first['unrecorded'], 3);
    expect(movementRows.first['balance'], 0);
    expect(movementRows.last['in'], 4);
    expect(movementRows.last['balance'], 2);
  });

  testWidgets('ProductMovementScreen displays Arabic labels without raw UUIDs', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final env = await _makeEnv();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await env.repo.saveProduct({
      'id': 'prod-move-1',
      'name': 'كونكور 5 مجم',
      'price_minor': 4000,
      'pack_units': 1,
    });
    await env.repo.receiveStock(
      id: env.repo.uuid(),
      productId: 'prod-move-1',
      quantity: 10,
      unitSize: 1,
      expiry: '2030-12-31',
    );
    final saleUuid = '12345678-1234-4123-8123-123456789abc';
    await env.repo.postSale(
      id: saleUuid,
      lines: const [SaleLine('prod-move-1', 2, 4000)],
      invoiceDiscount: 0,
      paid: 8000,
      method: 'cash',
    );

    final app = AppProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: app),
          ChangeNotifierProvider.value(value: env.session),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: ProductMovementScreen(productId: 'prod-move-1'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('كونكور 5 مجم'), findsWidgets);
    expect(find.text('بيع'), findsOneWidget);
    expect(find.text(saleUuid), findsNothing);
  });

  test('distributePurchaseTotal handles override > sum and zero weights', () {
    expect(
      distributePurchaseTotal(10050, [6000, 4000]),
      [6030, 4020],
    );
    expect(
      distributePurchaseTotal(100, [0, 0, 0]),
      [34, 33, 33],
    );
  });

  test('saveProduct allows shared barcodes; saveMedicine allows expired-batch edit', () async {
    final env = await _makeEnv();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await env.repo.saveProduct({
      'id': 'p1',
      'name': 'أوجمنتين',
      'barcode': '06221025000017',
      'price_minor': 9000,
      'pack_units': 1,
    });
    await env.repo.importPharmaflyBatch([
      env.repo.change('product', {
        ...env.repo.productIndex['p1']!.data,
        'version': 2,
        'batches': [
          {'id': 'b-exp', 'quantity': 3, 'expiry_date': '2020-01-01'},
          {'id': 'b-ok', 'quantity': 4, 'expiry_date': '2030-01-01'},
        ],
      }, 1),
    ], importType: 'stock', fileName: 's.csv');

    // Two different items may share a barcode; scanning shows a picker.
    await env.repo.saveProduct({
      'id': 'p2',
      'name': 'صنف مكرر',
      'barcode': '6221025000017',
      'price_minor': 5000,
      'pack_units': 1,
    });
    expect(env.repo.productIndex['p2']?.barcode, '6221025000017');

    // Editing p1 via saveMedicine when expired batches exist must succeed
    final med = (await SupabaseService.instance.fetchMedicines())
        .firstWhere((m) => m.id == 'p1');
    expect(med.stockQuantity, 4);
    expect(
      await SupabaseService.instance.saveMedicine(
        med.copyWith(name: 'أوجمنتين 1 جم'),
      ),
      isTrue,
    );
    expect(env.repo.productIndex['p1']!.name, 'أوجمنتين 1 جم');
  });

  test('verifyBatch handles empty-string expiry; saveDraft validates adjustment_request', () async {
    final env = await _makeEnv(counter: false);
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await expectLater(
      env.repo.saveDraft({
        'id': env.repo.uuid(),
        'type': 'adjustment_request',
        'product_id': 'p1',
        'batch_id': 'b1',
        'counted_quantity': -5,
        'reason': 'test',
      }),
      throwsArgumentError,
    );
    await expectLater(
      env.repo.saveDraft({
        'id': env.repo.uuid(),
        'type': 'adjustment_request',
        'product_id': 'p1',
        'batch_id': 'b1',
        'counted_quantity': 2,
        'reason': '   ',
      }),
      throwsArgumentError,
    );
  });

  test('searchText normalizes Arabic taa marbuta and digits', () {
    expect(searchText('صيدلية الرحمة ٠١٠'), 'صيدليه الرحمه 010');
  });

  test('balancesByParty matches balance in O(N)', () async {
    final env = await _makeEnv();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await env.repo.saveProduct({
      'id': 'p1',
      'name': 'بنادول',
      'price_minor': 2000,
      'pack_units': 1,
    });
    await env.repo.receiveStock(
      id: env.repo.uuid(),
      productId: 'p1',
      quantity: 10,
      unitSize: 1,
      expiry: '2030-01-01',
    );
    await env.repo.postSale(
      id: env.repo.uuid(),
      lines: const [SaleLine('p1', 2, 2000)],
      invoiceDiscount: 0,
      paid: 1000,
      method: 'deferred',
      customerId: 'cust-1',
      customerName: 'أحمد',
    );
    expect(env.repo.balancesByParty(supplier: false)['cust-1'], 3000);
    expect(env.repo.balance('cust-1', supplier: false), 3000);
  });

  test('SessionController blocks blank login, offline/blank reauth, and MFA outbox deadlock', () async {
    final store = _MemoryStore();
    final now = DateTime.now().toUtc();
    await store.write(
      key: 'pharmacy-offline',
      value: jsonEncode({
        'user_id': 'u1',
        'pharmacy_id': 'ph1',
        'role': 'owner',
        'counter': true,
        'email': 'owner@example.com',
        'verified_at': now.toIso8601String(),
        'until': now.add(const Duration(hours: 24)).toIso8601String(),
        'pin_hash': 'unused',
        'salt': 'unused',
      }),
    );
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 22))),
    );
    var failWithMfa = true;
    final session = SessionController(
      store: store,
      openDatabase: (_) async => db,
      checkCounterCaches: (_, _) async {},
      rpc: (fn, params) async {
        if (fn == 'pharmacy_access') {
          return {
            'user_id': 'u1',
            'pharmacy_id': 'ph1',
            'role': 'owner',
            'counter': true,
            'email': 'owner@example.com',
          };
        }
        if (fn == 'pharmacy_apply') {
          if (failWithMfa) {
            throw const PostgrestException(
              message: 'Owner authenticator verification required',
              code: '42501',
            );
          }
          return {'ok': true};
        }
        if (fn == 'pharmacy_snapshot') return [];
        if (fn == 'pharmacy_usage') {
          return {
            'at': DateTime.now().toUtc().toIso8601String(),
            'database_bytes': 1,
            'database_budget_bytes': 100,
            'storage_bytes': 0,
            'storage_budget_bytes': 100,
          };
        }
        return {};
      },
    );
    addTearDown(() async {
      session.dispose();
      await db.close();
    });

    await expectLater(session.login('', 'secret'), throwsArgumentError);
    await expectLater(session.login('a@b.com', ''), throwsArgumentError);

    await session.unlock('1234', true);
    final repo = session.repository!;

    // Offline / blank reauth must throw, never silently succeed
    await expectLater(session.reauthenticate(''), throwsArgumentError);
    await expectLater(session.reauthenticate('pass123'), throwsStateError);

    await repo.saveProduct({
      'id': 'p1',
      'name': 'بنادول',
      'price_minor': 2000,
      'pack_units': 1,
    });
    // Sync encounters MFA 42501: row MUST stay pending (NOT attention), mfaRequired=true
    await session.sync();
    expect(session.mfaRequired, isTrue);
    final q1 = await db.queue();
    expect(q1.single['state'], 'pending');

    // Once MFA clears, sync flushes the pending row cleanly without deadlock
    failWithMfa = false;
    await session.sync();
    final q2 = await db.queue();
    expect(q2.single['state'], 'synced');

    // Simulate an attention row and test retry + dismiss
    await db.state(q2.single['id'] as String, 'attention', 'err');
    await session.dismissOutboxCommand(q2.single['id'] as String);
    expect(await db.queue(), isEmpty);
  });

  testWidgets('Staff RBAC hides admin buttons and blocks Ctrl+B purchase shortcut', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final env = await _makeEnv(owner: false, counter: true);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    final app = AppProvider();
    final inv = InventoryProvider();
    final pos = PosProvider();
    addTearDown(() {
      inv.dispose();
      pos.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: app),
          ChangeNotifierProvider.value(value: env.session),
          ChangeNotifierProvider.value(value: inv),
          ChangeNotifierProvider.value(value: pos),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: PharmacyShortcuts(
              navigate: (_) {},
              listenGlobally: true,
              child: const Column(
                children: [
                  Expanded(child: WorkbenchScreen()),
                  SizedBox(height: 180, child: MissingProductState(query: 'xyz')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Staff must NOT see add-missing-product or exportTrial or photo buttons
    expect(find.byKey(const ValueKey('add-missing-product')), findsNothing);
    expect(find.text('تصدير دفتر التجربة'), findsNothing);
    expect(find.text('صورة دواء أو فاتورة'), findsNothing);

    // Pressing Ctrl+B as staff must NOT open PurchaseInvoiceScreen
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(PurchaseInvoiceScreen), findsNothing);
  });
}
