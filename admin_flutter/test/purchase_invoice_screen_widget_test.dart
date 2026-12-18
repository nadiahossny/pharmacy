// Widget checks for the purchase invoice screen: loading a saved invoice for
// editing, supplier link reset when a new name is typed, and save-edit.
import 'package:admin_flutter/core/app_identity.dart';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/views/purchase_invoice_screen.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

void main() {
  testWidgets('edit a saved purchase invoice and relink supplier safely',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'language_code': 'ar'});
    final db = LocalDatabase(
        NativeDatabase.memory(), Vault(SecretKey(List.filled(32, 9))));
    final repo = PharmacyRepository(db,
        actorId: 'owner-1', deviceId: 'device-1', owner: true, counter: true);
    final session = SessionController(store: _MemoryStore())
      ..repository = repo
      ..demo = true;
    SupabaseService.instance.repository = repo;
    final app = AppProvider();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      session.dispose();
      repo.dispose();
      await db.close();
    });

    late Json doc;
    await tester.runAsync(() async {
      await repo.reload();
      for (final id in ['p1', 'p2']) {
        await repo.saveProduct({
          'id': id, 'name': 'صنف $id', 'price_minor': 10000, 'pack_units': 1,
        });
      }
      await repo.saveSupplier({'id': 's1', 'name': 'ابن سينا'});
      await repo.receivePurchase({
        'id': 'inv1', 'party_id': 's1', 'supplier_name': 'ابن سينا',
        'reference': 'R-9', 'invoice_date': '2026-12-01', 'paid_minor': 0,
        'lines': [
          for (final id in ['p1', 'p2'])
            {
              'product_id': id, 'quantity': 10, 'unit_size': 1, 'bonus': 2,
              'unit_price_minor': 7600, 'discount_minor': 0,
              'batch_number': 'B', 'expiry_date': '2029-01-31',
              'qty_boxes': 10, 'qty_parts': 0, 'bonus_boxes': 2,
              'tax_pct': 0, 'base_discount_pct': 20, 'extra_discount_pct': 5,
            },
        ],
      });
      doc = repo.documents.firstWhere((d) => d['id'] == 'inv1');
    });

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: app),
        ChangeNotifierProvider.value(value: session),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: PurchaseInvoiceScreen(existingInvoice: doc)),
      ),
    ));
    await tester.pumpAndSettle();

    // Header and both lines are loaded; computed nets match (760 each).
    expect(find.text('R-9'), findsOneWidget);
    expect(find.text('2026-12-01'), findsOneWidget);
    // Each row shows 760.00 as its net and as the manual-net hint.
    expect(find.text('760.00'), findsNWidgets(4));
    expect(find.text('إلغاء / حذف الفاتورة بالكامل'), findsOneWidget);

    // Typing a new warehouse name drops the old supplier link immediately.
    final supplier = find.byKey(const ValueKey('purchase-supplier-input'));
    await tester.enterText(supplier, 'مخزن جديد');
    await tester.pump();
    expect(find.text('اسم جديد: هيتسجل كمورد جديد عند الحفظ'), findsOneWidget);
    await tester.enterText(supplier, 'ابن سينا');
    await tester.pump();
    expect(find.text('مورد مسجّل'), findsOneWidget);

    // Remove item 2, then save the edit.
    await tester.tap(find.byKey(const ValueKey('purchase-remove-row-1')));
    await tester.pump();
    // Row net + its hint + the paper-total hint in the footer.
    expect(find.text('760.00'), findsNWidgets(3));
    await tester.tap(find.text('إنهاء الفاتورة (Enter)'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('حفظ التعديل (Enter)'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    final edited = repo.documents.firstWhere((d) => d['id'] == 'inv1');
    expect(edited['total_minor'], 76000);
    expect((edited['lines'] as List).length, 1);
    expect(repo.productIndex['p2']!.stock, 0);
    expect(repo.balance('s1', supplier: true), 76000);
  });

  testWidgets(
      'checklist 1–3: shared barcode picker, 76/box + tax, new warehouse + old date',
      (tester) async {
    tester.view.physicalSize = const Size(1700, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'language_code': 'ar'});
    final db = LocalDatabase(
        NativeDatabase.memory(), Vault(SecretKey(List.filled(32, 8))));
    final repo = PharmacyRepository(db,
        actorId: 'owner-1', deviceId: 'device-1', owner: true, counter: true);
    final session = SessionController(store: _MemoryStore())
      ..repository = repo
      ..demo = true;
    SupabaseService.instance.repository = repo;
    final app = AppProvider();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      session.dispose();
      repo.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      await repo.reload();
      // Scenario 1: two different items share one barcode — saving is allowed.
      await repo.saveProduct({
        'id': 'pa', 'name': 'كونجستال (شركة أ)', 'barcode': '6223000111222',
        'price_minor': 10000, 'pack_units': 1,
      });
      await repo.saveProduct({
        'id': 'pb', 'name': 'كونجستال (شركة ب)', 'barcode': '6223000111222',
        'price_minor': 10000, 'pack_units': 1,
      });
      await repo.saveSupplier({'id': 's-old', 'name': 'ابن سينا'});
    });

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: app),
        ChangeNotifierProvider.value(value: session),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: PurchaseInvoiceScreen()),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('purchase-ref-input')), 'INV-77');
    // Scenario 3: pick a registered supplier, then replace it with a new warehouse.
    final supplier = find.byKey(const ValueKey('purchase-supplier-input'));
    await tester.enterText(supplier, 'ابن');
    await tester.pumpAndSettle();
    await tester.tap(find.text('ابن سينا').last);
    await tester.pumpAndSettle();
    expect(find.text('مورد مسجّل'), findsOneWidget);
    await tester.enterText(supplier, 'مخزن النور');
    await tester.pumpAndSettle();
    expect(find.text('اسم جديد: هيتسجل كمورد جديد عند الحفظ'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('purchase-date-input')), '2026-12-10');

    // Scenario 1: scan the shared barcode -> picker, choose company B.
    Future<void> scanInto(int row, String name) async {
      await tester.enterText(find.byKey(ValueKey('purchase-item-$row')), '6223000111222');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('متسجل على أكتر من صنف'), findsOneWidget);
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await scanInto(0, 'كونجستال (شركة ب)');
    // Scenario 2, item 1: 10 boxes, bonus 2, 20% + 5%, exempt.
    Future<void> fill(int row, Map<int, String> cells, String expiry) async {
      for (final e in cells.entries) {
        await tester.enterText(find.byKey(ValueKey('purchase-cell-$row-${e.key}')), e.value);
      }
      await tester.enterText(find.byKey(ValueKey('purchase-expiry-$row')), expiry);
      await tester.pump();
    }

    await fill(0, {1: '10', 3: '0', 4: '20', 5: '5', 7: '2'}, '12/29');
    expect(find.text('760.00'), findsWidgets);
    expect(find.text('63.33'), findsOneWidget, reason: 'cost per box after bonus');

    await tester.tap(find.text('إضافة سطر جديد (أو اضغط Enter في آخر خانة)'));
    await tester.pumpAndSettle();
    await scanInto(1, 'كونجستال (شركة أ)');
    // Item 2: same but taxable 14% -> 866.40, then manual paper net 866.50.
    await fill(1, {1: '10', 3: '14', 4: '20', 5: '5', 7: '2'}, '12/29');
    expect(find.text('866.40'), findsWidgets);
    await tester.enterText(find.byKey(const ValueKey('purchase-net-override-1')), '866.50');
    await tester.pump();
    expect(find.text('866.50'), findsWidgets);
    // Footer: real tax total (only item 2), not a fake 1%.
    expect(find.text('إجمالي الضريبة'), findsOneWidget);
    expect(find.text('106.41 ج.م'), findsOneWidget);
    expect(find.text('1626.50 ج.م'), findsOneWidget, reason: 'net = 760 + 866.50');

    await tester.tap(find.text('إنهاء الفاتورة (Enter)'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('حفظ وتحديث المخزون (Enter)'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();

    final doc = repo.documents.firstWhere((d) => d['type'] == 'purchase');
    expect(doc['invoice_date'], '2026-12-10');
    expect(doc['total_minor'], 162650);
    expect(doc['tax_total_minor'], 10641);
    final newSupplier = repo.suppliers.firstWhere((s) => s['name'] == 'مخزن النور');
    expect(doc['party_id'], newSupplier['id']);
    expect(repo.balance('s-old', supplier: true), 0);
    expect(repo.balance(newSupplier['id'] as String, supplier: true), 162650);
    expect(repo.productIndex['pb']!.stock, 12);
    expect(repo.productIndex['pa']!.stock, 12);
    expect((repo.productIndex['pb']!.cost * 100).round(), (76000 / 12 * 100).round());
  });
}
