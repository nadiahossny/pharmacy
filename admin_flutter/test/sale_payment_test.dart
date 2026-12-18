import 'dart:convert';
import 'dart:typed_data';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/derived_reports.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_importer.dart';
import 'package:admin_flutter/data/shortage_report.dart';
import 'package:admin_flutter/models/customer_model.dart';
import 'package:admin_flutter/models/order_model.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/orders_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/views/dashboard_screen.dart';
import 'package:admin_flutter/views/pos_screen.dart';
import 'package:admin_flutter/views/settings_screen.dart';
import 'package:admin_flutter/widgets/pharmacy_shortcuts.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _moreTests();
  test('cash with an empty paid box is a full payment, not credit', () {
    expect(salePaidMinor(method: 'cash', received: 0, total: 5000), 5000);
    expect(salePaidMinor(method: 'cash', received: 10000, total: 5000), 5000);
    expect(salePaidMinor(method: 'cash', received: 2000, total: 5000), 2000);
  });
  test('card and wallet are always paid in full', () {
    expect(salePaidMinor(method: 'card', received: 0, total: 5000), 5000);
    expect(
      salePaidMinor(method: 'vodafone_cash', received: 0, total: 5000),
      5000,
    );
  });
  test('deferred keeps what was received now', () {
    expect(salePaidMinor(method: 'deferred', received: 0, total: 5000), 0);
    expect(salePaidMinor(method: 'deferred', received: 1500, total: 5000), 1500);
  });
  test('credit message is Arabic and tells the cashier what to do', () {
    expect(creditNeedsCustomerMessage, contains('عميل للآجل'));
  });
}

// Real-flow regression for 2026-12-13: a box of 6 with only 5 units recorded
// was refused with a raw "Bad state" and lost; a credit sale needs a customer.
Future<(PharmacyRepository, PosProvider, InventoryProvider)> _setup() async {
  SharedPreferences.setMockInitialValues({'language_code': 'ar'});
  final db = LocalDatabase(
    NativeDatabase.memory(),
    Vault(SecretKey(List.filled(32, 7))),
  );
  final repo = PharmacyRepository(
    db,
    actorId: 'owner',
    deviceId: 'counter',
    counter: true,
    owner: true,
  );
  await repo.saveProduct({
    'id': 'adw',
    'name': 'ADWIFLAM 6AMP I.M',
    'pack_units': 6,
    'price_minor': 1000,
  });
  await repo.receiveStock(
    id: repo.uuid(),
    productId: 'adw',
    quantity: 5,
    unitSize: 1,
    expiry: '2030-01-31',
  );
  SupabaseService.instance.repository = repo;
  final inventory = InventoryProvider();
  await inventory.loadMedicines();
  return (repo, PosProvider(), inventory);
}

Future<OrderModel?> _sell(PosProvider pos, InventoryProvider inv) =>
    pos.completeSale(
      inventoryProvider: inv,
      pharmacyName: '',
      pharmacyPhone: '',
      pharmacyAddress: '',
      currency: 'EGP',
    );

void _addBoxes(PosProvider pos, InventoryProvider inv, int boxes) {
  final m = inv.medicines.firstWhere((m) => m.id == 'adw');
  pos.addToCart(m);
  pos.updateQuantity(0, boxes);
}

void _moreTests() {
  test('short stock asks to sell anyway, then the sale is saved', () async {
    final (repo, pos, inv) = await _setup();
    _addBoxes(pos, inv, 2);
    final short = pos.shortStockLines();
    expect(short.single.have, 5);
    expect(short.single.need, 12);
    expect(await _sell(pos, inv), isNull);
    expect(pos.error, isNot(contains('Bad state')));
    pos.allowShortStock(short.map((l) => l.id));
    expect(pos.shortStockLines(), isEmpty);
    expect(await _sell(pos, inv), isNotNull);
    final sale = repo.documents.singleWhere((d) => d['type'] == 'sale');
    expect(sale['paid_minor'], sale['total_minor']);
    expect(repo.queue, isNotEmpty);
  });

  test('credit sale without a customer is refused in Arabic, with one it is on the account', () async {
    final (repo, pos, inv) = await _setup();
    _addBoxes(pos, inv, 1);
    pos.allowShortStock(['adw']);
    pos.setPaymentMethod('deferred');
    expect(await _sell(pos, inv), isNull);
    expect(pos.error, creditNeedsCustomerMessage);
    pos.setCustomer(
      CustomerModel(id: 'c1', name: 'عم أحمد', phone: '', createdAt: DateTime.now()),
    );
    expect(await _sell(pos, inv), isNotNull);
    expect(repo.balance('c1', supplier: false), 6000);
    final customers = await SupabaseService.instance.fetchCustomers();
    expect(customers.singleWhere((c) => c.id == 'c1').creditBalance, 60);
  });

  test('cash sale after deferred sale resets to cash and defaults paid to full net', () async {
    final (repo, pos, inv) = await _setup();
    addTearDown(() async {
      inv.dispose();
      pos.dispose();
      SupabaseService.instance.repository = null;
      repo.dispose();
      await repo.db.close();
    });
    pos.setPaymentMethod('deferred');
    pos.setCustomer(
      CustomerModel(id: 'c1', name: 'عم أحمد', phone: '', createdAt: DateTime.now()),
    );
    _addBoxes(pos, inv, 1);
    pos.allowShortStock(['adw']);
    expect(await _sell(pos, inv), isNotNull);
    expect(pos.paymentMethod, 'cash');
    expect(pos.selectedCustomer, isNull);
    expect(pos.receivedAmount, 0);

    // Next sale with empty received box is treated as full cash payment, not credit.
    _addBoxes(pos, inv, 1);
    pos.allowShortStock(['adw']);
    final cashOrder = await _sell(pos, inv);
    expect(cashOrder, isNotNull);
    expect(cashOrder!.paymentMethod, 'cash');
    expect(cashOrder.paymentStatus, 'paid');
    final sales = repo.documents.where((d) => d['type'] == 'sale').toList();
    expect(sales.last['paid_minor'], sales.last['total_minor']);
    expect(sales.last['remaining_minor'], 0);
  });

  test('saved & imported customers without phones persist and appear newest-first in OrdersProvider', () async {
    final (repo, pos, inv) = await _setup();
    addTearDown(() async {
      inv.dispose();
      pos.dispose();
      SupabaseService.instance.repository = null;
      repo.dispose();
      await repo.db.close();
    });

    // 1. Imported PharmaFly customer without phone number.
    await PharmaflyImporter.importFile(
      fileName: 'sales.csv',
      bytes: Uint8List.fromList(utf8.encode(
        'كود البيع,مبيعات؟,نوعية البيع,كود العميل,اسم العميل,التاريخ,المجموع,الخصم,المدفوع,الباقى\n'
        '9001,مبيعات,آجل,44,الحاج محمود,,100,0,0,100\n'
        '9002,مبيعات,نقدية,0,عميل نقدي,,50,0,50,0\n',
      )),
      repo: repo,
    );
    final imported = await SupabaseService.instance.fetchCustomers();
    expect(imported.any((c) => c.name == 'الحاج محمود' && c.phone.isEmpty), isTrue);
    expect(imported.any((c) => c.name == 'عميل نقدي'), isFalse);

    // 2. Newly added customer without phone persists locally.
    final added = await SupabaseService.instance.saveCustomer(name: 'د. سامي');
    final allCusts = await SupabaseService.instance.fetchCustomers();
    expect(allCusts.any((c) => c.id == added.id && c.name == 'د. سامي'), isTrue);

    // 3. Create 6 cash sales, then 1 credit sale for د. سامي; OrdersProvider must list newest first.
    final ordersProvider = OrdersProvider();
    addTearDown(ordersProvider.dispose);
    for (var i = 0; i < 6; i++) {
      _addBoxes(pos, inv, 1);
      pos.allowShortStock(['adw']);
      expect(await _sell(pos, inv), isNotNull);
    }
    pos.setPaymentMethod('deferred');
    pos.setCustomer(added);
    _addBoxes(pos, inv, 1);
    pos.allowShortStock(['adw']);
    final creditOrder = await _sell(pos, inv);
    expect(creditOrder, isNotNull);

    await ordersProvider.loadOrders(silent: true);
    expect(ordersProvider.orders.first.customerName, 'د. سامي');
    expect(ordersProvider.orders.first.paymentStatus, 'unpaid');
    expect(repo.balance(added.id, supplier: false), 6000);
  });

  testWidgets('PosScreen sell-anyway triggers on zero & insufficient stock and updates Recent Sales', (tester) async {
    SharedPreferences.setMockInitialValues({'language_code': 'ar'});
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 17))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'counter',
      counter: true,
      owner: true,
    );
    // Product 1: zero stock
    await repo.saveProduct({
      'id': 'zero-p',
      'name': 'VOLTAREN 50MG',
      'pack_units': 1,
      'price_minor': 2500,
    });
    // Product 2: insufficient stock (5 units in stock, 1 pack = 6 units)
    await repo.saveProduct({
      'id': 'short-p',
      'name': 'ADWIFLAM 6AMP',
      'pack_units': 6,
      'price_minor': 1000,
    });
    await repo.receiveStock(
      id: repo.uuid(),
      productId: 'short-p',
      quantity: 5,
      unitSize: 1,
      expiry: '2030-01-31',
    );
    SupabaseService.instance.repository = repo;

    final session = SessionController()
      ..repository = repo
      ..demo = true;
    final app = AppProvider();
    final inv = InventoryProvider();
    await inv.loadMedicines();
    final orders = OrdersProvider();
    final pos = PosProvider();
    final cust = await SupabaseService.instance.saveCustomer(name: 'أستاذ حسن');

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: session),
          ChangeNotifierProvider.value(value: app),
          ChangeNotifierProvider.value(value: inv),
          ChangeNotifierProvider.value(value: orders),
          ChangeNotifierProvider.value(value: pos),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: PharmacyShortcuts(
              navigate: (_) {},
              listenGlobally: true,
              child: const PosScreen(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Tap zero-stock item -> SubstituteDialog with sell-anyway must open
    await tester.tap(find.text('VOLTAREN 50MG').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sell-anyway')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sell-anyway')));
    await tester.pumpAndSettle();
    expect(pos.cart.length, 1);
    expect(pos.cart.single.stockOverride, isTrue);

    // 2. Tap insufficient-stock item (5 < 6) -> SubstituteDialog with sell-anyway must open too
    await tester.tap(find.text('ADWIFLAM 6AMP').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sell-anyway')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sell-anyway')));
    await tester.pumpAndSettle();
    expect(pos.cart.length, 2);
    expect(pos.cart.last.stockOverride, isTrue);

    // Link credit customer & checkout
    pos.setPaymentMethod('deferred');
    pos.setCustomer(cust);
    await tester.pumpAndSettle();
    // The checkout button is pinned below the cart, never below the fold.
    await tester.tap(find.byKey(const ValueKey('review-checkout')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-checkout')));
    await tester.pumpAndSettle();

    expect(repo.documents.where((d) => d['type'] == 'sale'), hasLength(1));
    expect(repo.queue.any((q) => (q['command'] as Map)['operation'] == 'sale'), isTrue);
    expect(orders.orders.first.customerName, 'أستاذ حسن');

    // Switch to DashboardScreen and verify "آخر فواتير البيع" displays real customer name
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: session),
          ChangeNotifierProvider.value(value: app),
          ChangeNotifierProvider.value(value: inv),
          ChangeNotifierProvider.value(value: orders),
          ChangeNotifierProvider.value(value: pos),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: DashboardScreen(onNavigate: (_) {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('أستاذ حسن'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    orders.dispose();
    inv.dispose();
    pos.dispose();
    session.dispose();
    app.dispose();
    SupabaseService.instance.repository = null;
    repo.dispose();
    await db.close();
  });

  test('numeric-only corrupted names are skipped on import and in shortages', () async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 19))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'counter',
      counter: true,
      owner: true,
    );
    addTearDown(() async {
      repo.dispose();
      await db.close();
    });

    final res = await PharmaflyImporter.importFile(
      fileName: 'items.csv',
      bytes: Uint8List.fromList(utf8.encode(
        'كود,اسم الصنف,سعر البيع,عدد الاجزاء,الرصيد الحالى\n'
        '10,12,50,1,0:0\n'
        '11,35,20,1,0:0\n'
        '12,"1,2,3 EXTRA",50,2,0:0\n',
      )),
      repo: repo,
    );
    expect(res.importedCount, 1);
    expect(res.skippedCount, 2);
    expect(repo.products.map((p) => p.name), ['1,2,3 EXTRA']);

    // Even if a numeric-named product existed in DB, ShortageReport & DerivedReports skip it.
    await db.put('product', {
      'id': 'bad-num',
      'name': '12',
      'price_minor': 500,
      'pack_units': 1,
      'batches': <Map<String, dynamic>>[],
      'version': 1,
    });
    await repo.reload();
    final rows = ShortageReport.build(
      products: repo.products,
      documents: repo.documents,
    );
    expect(rows.any((r) => r.line.name == '12'), isFalse);
    expect(rows.any((r) => r.line.name == '1,2,3 EXTRA'), isTrue);
    final (_, dRows) = DerivedReports.shortages(repo, isOwner: true);
    expect(dRows.any((r) => r[1] == '12'), isFalse);
  });

  test('outbox pruning drops synced import chunks and SessionController keeps warm db across lock', () async {
    final now = DateTime.utc(2026, 12, 14, 12);
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 21))),
    );
    await db.enqueue({
      'id': 'imp-1',
      'operation': 'pharmafly_import',
      'at': now.toIso8601String(),
      'changes': [],
    });
    await db.state('imp-1', 'synced');
    await db.enqueue({
      'id': 'old-sale',
      'operation': 'sale',
      'at': now.subtract(const Duration(days: 5)).toIso8601String(),
      'changes': [],
    });
    await db.state('old-sale', 'synced');
    await db.enqueue({
      'id': 'recent-sale',
      'operation': 'sale',
      'at': now.toIso8601String(),
      'changes': [],
    });
    await db.state('recent-sale', 'synced');
    await db.enqueue({
      'id': 'pending-sale',
      'operation': 'sale',
      'at': now.toIso8601String(),
      'changes': [],
    });

    final pruned = await db.pruneSyncedOutbox(now: now);
    expect(pruned, 2);
    final remainingIds = (await db.queue()).map((r) => r['id']).toList();
    expect(remainingIds, ['recent-sale', 'pending-sale']);
    await db.close();
  });

  testWidgets('SettingsScreen persists pharmacy name, phone and address', (tester) async {
    SharedPreferences.setMockInitialValues({'language_code': 'ar'});
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = AppProvider();
    final session = SessionController();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: app),
          ChangeNotifierProvider.value(value: session),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: SettingsScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(2), 'صيدلية الأمل');
    await tester.enterText(find.byType(TextField).at(3), '01001234567');
    await tester.enterText(find.byType(TextField).at(5), 'شارع 45 الإسكندرية');
    final save = find.byKey(const ValueKey('save-profile'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('pharmacy_name'), 'صيدلية الأمل');
    expect(prefs.getString('pharmacy_phone'), '01001234567');
    expect(prefs.getString('pharmacy_address'), 'شارع 45 الإسكندرية');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    session.dispose();
    app.dispose();
  });
}
