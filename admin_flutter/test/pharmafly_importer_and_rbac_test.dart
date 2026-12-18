import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/derived_reports.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_importer.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/orders_provider.dart';
import 'package:admin_flutter/views/dashboard_screen.dart';
import 'package:admin_flutter/views/inventory_screen.dart';
import 'package:admin_flutter/views/pharmafly_import_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await (FontLoader('Cairo')
          ..addFont(rootBundle.load('assets/fonts/Cairo.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  Future<(LocalDatabase, PharmacyRepository)> openRepo({
    required bool owner,
    DateTime? clockNow,
  }) async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 5))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: owner ? 'mgr-1' : 'staff-1',
      actorEmail: owner ? 'manager@pharmacy.com' : 'cashier@pharmacy.com',
      actorName: owner ? 'Manager' : 'Cashier',
      deviceId: 'dev-1',
      counter: true,
      owner: owner,
      clock: () => clockNow ?? DateTime(2026, 12, 1, 10, 0),
    );
    await repo.reload();
    return (db, repo);
  }

  test('parsePacksUnits handles Packs:Units, Arabic digits, and edge cases', () {
    expect(parsePacksUnits('12028:0', unitsPerPack: 3), (12028, 0));
    expect(parsePacksUnits('5:3', unitsPerPack: 10), (5, 3));
    expect(parsePacksUnits('١٠:٢', unitsPerPack: 4), (10, 2));
    expect(parsePacksUnits('-2:0', unitsPerPack: 2), (0, 0));
    expect(parsePacksUnits('1.5', unitsPerPack: 10), (1, 5));
    expect(parsePacksUnits('', unitsPerPack: 5), (0, 0));
  });

  test('PharmaflyImporter detects Arabic and English headers regardless of order', () {
    expect(
      PharmaflyImporter.detect([
        'الباركود الدولى',
        'عدد الاجزاء',
        'الرصيد الحالى',
        'اسم الصنف',
        'كود',
        'سعر البيع',
      ]),
      PharmaflyEntityType.items,
    );
    expect(
      PharmaflyImporter.detect([
        'Item Code',
        'Product Name',
        'Public Price',
        'Units Per Pack',
        'Current Balance',
      ]),
      PharmaflyEntityType.items,
    );
    expect(
      PharmaflyImporter.detect(['Warehouse', 'Packs', 'Units', 'ID', 'Name']),
      PharmaflyEntityType.stock,
    );
    expect(
      PharmaflyImporter.detect(['الصلاحية الفعلية', 'العبوات', 'الوحدات', 'ID']),
      PharmaflyEntityType.expiry,
    );
    expect(
      PharmaflyImporter.detect(['المجموع', 'كود البيع', 'التاريخ']),
      PharmaflyEntityType.sales,
    );
    expect(
      PharmaflyImporter.detect(['رقم الفاتورة', 'تاريخ الفاتورة', 'اسم المورد']),
      PharmaflyEntityType.purchases,
    );
  });

  test('One-click importer upserts items, expiry, sales, purchases without duplicates and logs errors', () async {
    final (db, repo) = await openRepo(owner: true);
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });

    // 1. Import items (takreer el asnaf) including 3-decimal discount
    final itemsCsv1 = Uint8List.fromList(utf8.encode(
      'كود,اسم الصنف,سعر البيع,اسم المورد,نسبة الخصم,خصم اضافى,الضريبة,تصنيف الصنف,عدد الاجزاء,الرصيد الحالى,متوسط التكلفة,%متوسط التكلفة,الباركود الدولى\n'
      '1060,AUGMENTIN 1G,210,Ibnsina,24.571,2,0,Antibiotics,2,10:1,150,71.4,6221060\n'
      ',MISSING CODE,50,Ibnsina,0,0,0,General,1,1:0,30,60,123',
    ));
    final res1 = await PharmaflyImporter.importFile(
      fileName: 'takreer el asnaf.csv',
      bytes: itemsCsv1,
      repo: repo,
    );
    expect(res1.entityType, PharmaflyEntityType.items);
    expect(res1.importedCount, 1);
    expect(res1.updatedCount, 0);
    expect(res1.errors.length, 1);
    expect(res1.toErrorCsv(), contains('MISSING CODE'));
    expect(repo.products.length, 1);
    expect(repo.products.single.stock, 21);
    expect(repo.products.single.discountPct, 24.571);
    expect(repo.products.single.barcode, '6221060');
    expect(
      repo.queue.where((q) => (q['command'] as Json)['operation'] == 'pharmafly_import').length,
      1,
    );

    // 2. Re-import updated item (upsert, no duplicates)
    final itemsCsv2 = Uint8List.fromList(utf8.encode(
      'كود,اسم الصنف,سعر البيع,عدد الاجزاء,الرصيد الحالى,الباركود الدولى\n'
      '1060,AUGMENTIN 1G,230,2,12:0,6221060',
    ));
    final res2 = await PharmaflyImporter.importFile(
      fileName: 'takreer el asnaf.csv',
      bytes: itemsCsv2,
      repo: repo,
    );
    expect(res2.importedCount, 0);
    expect(res2.updatedCount, 1);
    expect(repo.products.length, 1);
    expect(repo.products.single.stock, 24);
    expect(repo.products.single.priceFor(2), 23000);

    // 3. Import expiry batches for 1060
    final expiryCsv = Uint8List.fromList(utf8.encode(
      'ID,اسم الصنف,سعر البيع,الصلاحية الفعلية,العبوات,الوحدات,المخزن,الصلاحية الافتراضية\n'
      '1060,AUGMENTIN 1G,230,2027/05,5,1,Main,2027/05\n'
      '1060,AUGMENTIN 1G,230,2028/01,7,0,Main,2028/01',
    ));
    final resExp = await PharmaflyImporter.importFile(
      fileName: 'takreer enteha2 el sala7eiia.csv',
      bytes: expiryCsv,
      repo: repo,
    );
    expect(resExp.updatedCount, 1);
    expect(repo.products.single.batches.length, 2);
    expect(repo.products.single.stock, 25);

    // 4. Import sales (including negative returns & text profit_1/profit_2) and purchases (including duplicate invoice #11 + 3-decimal tax)
    final salesCsv = Uint8List.fromList(utf8.encode(
      'كود البيع,مبيعات؟,نوعية البيع,المنتسب 1,المنتسب 2,التاريخ,المجموع,الخصم,المدفوع,الباقى,اسم البائع\n'
      '250420,مبيعات,نقدية,Affiliate-A,12.5,1/10/2024,140.5,0,140.5,0,Cashier A\n'
      '250424,مرتجعات,نقدية,,,1/10/2024,-240,0,-240,0,Cashier A',
    ));
    final resSales1 = await PharmaflyImporter.importFile(
      fileName: 'el mabee3at.csv',
      bytes: salesCsv,
      repo: repo,
    );
    final resSales2 = await PharmaflyImporter.importFile(
      fileName: 'el mabee3at.csv',
      bytes: salesCsv,
      repo: repo,
    );
    expect(resSales1.importedCount, 2);
    expect(resSales2.updatedCount, 2);
    final importedSales = repo.documents.where((d) => d['type'] == 'pharmafly_sale').toList();
    expect(importedSales.length, 2);
    expect(importedSales.firstWhere((d) => d['sale_id'] == '250420')['profit_1'], 'Affiliate-A');
    expect(importedSales.firstWhere((d) => d['sale_id'] == '250424')['total'], -240.0);

    final purchasesCsv = Uint8List.fromList(utf8.encode(
      'رقم الفاتورة,تاريخ الفاتورة,العملية,اسم المورد,المجموع المطبوع,1% ضريبة,اول ادخال للفاتورة كان بواسطة,اخر تعديل للفاتورة بواسطة\n'
      '11,1/1/2002,مشتريات,صيدلية د.حسني محمد علي,1134.81,11.082,Manager,Manager\n'
      '11,1/1/2002,مشتريات,صيدلية د.حسني محمد علي,1902.27,18.576,Manager,Manager',
    ));
    final resPur1 = await PharmaflyImporter.importFile(
      fileName: 'takrer moshtaraiat.csv',
      bytes: purchasesCsv,
      repo: repo,
    );
    final resPur2 = await PharmaflyImporter.importFile(
      fileName: 'takrer moshtaraiat.csv',
      bytes: purchasesCsv,
      repo: repo,
    );
    expect(resPur1.importedCount, 2);
    expect(resPur2.updatedCount, 2);
    final importedPurchases = repo.documents.where((d) => d['type'] == 'pharmafly_purchase').toList();
    expect(importedPurchases.length, 2);
    expect(importedPurchases.any((d) => d['tax_1_pct'] == 11.082), true);
    expect(importedPurchases.any((d) => d['tax_1_pct'] == 18.576), true);
  });

  test('DerivedReports calculates Shortages, 90-day Stagnant, and Expiry Grouped accurately with RBAC masking', () async {
    final now = DateTime(2026, 12, 1, 10, 0);
    final (db, repo) = await openRepo(owner: true, clockNow: now);
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });

    await repo.saveSupplier({'id': 'sup-1', 'name': 'Ibnsina'});
    await repo.saveProduct({
      'id': 'p-fast',
      'source_id': '100',
      'name': 'FAST MOVER',
      'price_minor': 500,
      'pack_price_minor': 1000,
      'pack_units': 2,
      'min_stock_alert': 5,
      'primary_vendor': 'Ibnsina',
      'discount_pct': 18,
      'category': 'OTC',
    });
    await repo.saveProduct({
      'id': 'p-slow',
      'source_id': '200',
      'name': 'STAGNANT ITEM',
      'price_minor': 500,
      'pack_price_minor': 1000,
      'pack_units': 2,
      'min_stock_alert': 2,
      'primary_vendor': 'United',
      'category': 'Chronic',
    });

    // Purchase p-fast (only 2 units so it's a shortage!) and p-slow (3 base units = 1.5 packs)
    await repo.receivePurchase({
      'id': repo.uuid(),
      'party_id': 'sup-1',
      'reference': 'PUR-1',
      'discount_minor': 0,
      'paid_minor': 0,
      'lines': [
        {
          'product_id': 'p-fast',
          'quantity': 1,
          'unit_size': 2,
          'bonus': 0,
          'unit_price_minor': 700,
          'discount_minor': 0,
          'discount_pct': 18,
          'batch_number': 'B1',
          'expiry_date': '2027-03-31',
        },
        {
          'product_id': 'p-slow',
          'quantity': 3,
          'unit_size': 1,
          'bonus': 0,
          'unit_price_minor': 400,
          'discount_minor': 0,
          'batch_number': 'B2',
          'expiry_date': '2027-03-31',
        },
      ],
    });

    // Sell 1 unit of p-fast today -> not stagnant; p-slow never sold -> stagnant!
    await repo.postSale(
      id: repo.uuid(),
      lines: [const SaleLine('p-fast', 1, 500, unitSize: 1)],
      invoiceDiscount: 0,
      paid: 500,
      method: 'cash',
    );

    // 1. Shortages (exact PharmaFly headers & columns)
    final ownerShortages = DerivedReports.shortages(repo, isOwner: true, now: now);
    final staffShortages = DerivedReports.shortages(repo, isOwner: false, now: now);
    expect(ownerShortages.$1, [
      'الكود', 'الاسم', 'المطلوب', 'ط', 'السعر', 'الموجود', 'المتوسط', 'المورد', 'ملاحظات', 'ن', 'اخر شراء', 'نسبة خصم اخر شراء',
    ]);
    expect(staffShortages.$1.contains('نسبة خصم اخر شراء'), false);
    expect(ownerShortages.$2.any((r) => r[0] == '100' && r[10] == 'Ibnsina' && r[11] == '18%'), true);

    // 2. Stagnant 90 days (Qnt as decimal packs = 1.5)
    final stagnant = DerivedReports.stagnant90Days(repo, now: now);
    expect(stagnant.$2.length, 1);
    expect(stagnant.$2.single[0], '200');
    expect(stagnant.$2.single[1], 'STAGNANT ITEM');
    expect(stagnant.$2.single[3], '1.5');

    // 3. Expiry Grouped by YYYY/MM
    final groupedOwner = DerivedReports.expiryGrouped(repo, isOwner: true, now: now);
    final groupedStaff = DerivedReports.expiryGrouped(repo, isOwner: false, now: now);
    expect(groupedOwner.$2.length, 1);
    expect(groupedOwner.$2.single[0], '2027/03');
    expect(groupedOwner.$2.single[2], '2'); // 2 batches in 2027/03
    expect(groupedOwner.$1.length, 7);
    expect(groupedStaff.$1.length, 6); // cost hidden for staff
  });

  test('Repository RBAC restricts staff to POS, customer returns, and shortage logging', () async {
    final (db, staffRepo) = await openRepo(owner: false);
    addTearDown(() async {
      await db.close();
      staffRepo.dispose();
    });

    // Seed product directly in DB as if synced from server
    await db.put('product', {
      'id': 'p1',
      'source_id': '100',
      'name': 'Panadol',
      'pack_units': 1,
      'price_minor': 1000,
      'batches': [
        {'id': 'b1', 'batch_number': 'B1', 'quantity': 10, 'expiry_date': '2028-01-01'},
      ],
      'version': 1,
    });
    await staffRepo.reload();

    // Staff CAN sell & log shortages
    await staffRepo.postSale(
      id: staffRepo.uuid(),
      lines: [const SaleLine('p1', 1, 1000)],
      invoiceDiscount: 0,
      paid: 1000,
      method: 'cash',
    );
    await staffRepo.saveDraft({
      'id': staffRepo.uuid(),
      'type': 'shortage_request',
      'name': 'Panadol',
      'code': '100',
      'requested': 5,
    });
    expect(staffRepo.drafts.length, 1);

    // Staff CANNOT manage catalog, receive purchases, import, or export backups
    await expectLater(
      staffRepo.saveProduct({'id': 'p2', 'name': 'X', 'price_minor': 100, 'pack_units': 1}),
      throwsStateError,
    );
    await expectLater(
      staffRepo.importPharmaflyBatch([], importType: 'items', fileName: 'a.csv'),
      throwsStateError,
    );
    await expectLater(
      staffRepo.backup('very long secure password'),
      throwsStateError,
    );
  });

  testWidgets('UI RBAC hides cost/profit columns and Manager actions from staff', (tester) async {
    SharedPreferences.setMockInitialValues({'language_code': 'ar'});
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final (db, staffRepo) = await openRepo(owner: false);
    await db.put('product', {
      'id': 'p1',
      'source_id': '100',
      'name': 'Panadol Extra',
      'pack_units': 2,
      'price_minor': 500,
      'pack_price_minor': 1000,
      'batches': [
        {'id': 'b1', 'quantity': 10, 'expiry_date': '2028-01-01'},
      ],
      'version': 1,
    });
    await staffRepo.reload();
    SupabaseService.instance.repository = staffRepo;

    final session = SessionController()
      ..repository = staffRepo
      ..demo = false;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppProvider()),
          ChangeNotifierProvider.value(value: session),
          ChangeNotifierProvider(create: (_) => OrdersProvider()),
          ChangeNotifierProvider(create: (_) => InventoryProvider()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Column(
              children: [
                Expanded(child: DashboardScreen(onNavigate: (_) {})),
                const Expanded(child: InventoryScreen()),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Staff must NOT see cost/profit columns or Manager-only actions
    expect(find.text('Cost Value'), findsNothing);
    expect(find.text('Average Profit'), findsNothing);
    expect(find.text('نسبة المكسب'), findsNothing);
    expect(find.text('إضافة دواء جديد'), findsNothing);
    expect(find.text('استيراد فارمافلاي'), findsNothing);
    expect(find.text('فاتورة مشتريات (Ctrl+B)'), findsNothing);

    // Importer screen also blocks staff
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppProvider()),
          ChangeNotifierProvider.value(value: session),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const PharmaflyImportScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('one-click-pharmafly-upload')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    SupabaseService.instance.repository = null;
    await db.close();
    staffRepo.dispose();
    session.dispose();
  });
}
