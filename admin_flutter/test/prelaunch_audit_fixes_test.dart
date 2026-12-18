import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/main.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/orders_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/services/invoice_ocr_service.dart';
import 'package:admin_flutter/services/smart_invoice_parser.dart';
import 'package:admin_flutter/views/workbench_screen.dart';

Future<({LocalDatabase db, PharmacyRepository repo, SessionController session})>
_makeEnv() async {
  SharedPreferences.setMockInitialValues({'language_code': 'ar'});
  final db = LocalDatabase(
    NativeDatabase.memory(),
    Vault(SecretKey(List.filled(32, 11))),
  );
  final repo = PharmacyRepository(
    db,
    actorId: 'owner-1',
    deviceId: 'device-1234567890abcdef',
    owner: true,
    counter: true,
  );
  final session = SessionController()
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

  test('fetchMedicines filters out numeric-only names but preserves 1,2,3 EXTRA', () async {
    final env = await _makeEnv();
    addTearDown(() async {
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    await env.repo.saveProduct({
      'id': 'p-12',
      'name': '12',
      'price_minor': 1000,
      'pack_units': 1,
    });
    await env.repo.saveProduct({
      'id': 'p-35',
      'name': '35',
      'price_minor': 2000,
      'pack_units': 1,
    });
    await env.repo.saveProduct({
      'id': 'p-123-extra',
      'name': '1,2,3 EXTRA',
      'price_minor': 5000,
      'pack_units': 2,
    });

    final meds = await SupabaseService.instance.fetchMedicines();
    final names = meds.map((m) => m.name).toList();
    expect(names, isNot(contains('12')));
    expect(names, isNot(contains('35')));
    expect(names, contains('1,2,3 EXTRA'));
  });

  testWidgets('WorkbenchScreen shows Arabic purchase details and hides raw UUIDs/keys', (
    tester,
  ) async {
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
      'id': 'med-1',
      'name': 'بانادول إكسترا',
      'price_minor': 3000,
      'pack_units': 2,
    });
    await env.repo.saveSupplier({
      'id': 'sup-uuid-1234567890',
      'name': 'شركة ابن سينا فارما',
      'phone': '01099887766',
      'representative': 'أحمد علي',
    });
    await env.repo.receivePurchase({
      'id': 'pur-11112222-3333',
      'party_id': 'sup-uuid-1234567890',
      'reference': 'INV-909',
      'discount_minor': 0,
      'paid_minor': 5000,
      'lines': [
        {
          'product_id': 'med-1',
          'quantity': 5,
          'bonus': 1,
          'unit_size': 2,
          'unit_price_minor': 2000,
          'discount_minor': 0,
          'batch_number': 'B-77',
          'expiry_date': '2030-05-31',
        },
      ],
    });
    await env.db.put('document', {
      'id': 'pf-pur-1',
      'type': 'pharmafly_purchase',
      'invoice_number': '110814',
      'reference': '110814',
      'invoice_date': '2026-10-25',
      'operation_type': 'مشتريات',
      'supplier_name': 'فارما أوفرسيز',
      'printed_total_minor': 25000,
      'tax_1_pct': 5,
      'total_minor': 25000,
      'at': '2026-10-25T00:00:00Z',
    });
    await env.db.put('document', {
      'id': 'pf-sale-1',
      'type': 'pharmafly_sale',
      'sale_id': '44001',
      'reference': '44001',
      'customer_name': 'عميل نقدي',
      'total_minor': 6000,
      'paid_minor': 6000,
      'remaining_minor': 0,
      'at': '2026-10-25T00:00:00Z',
    });
    await env.repo.reload();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppProvider()),
          ChangeNotifierProvider.value(value: env.session),
          ChangeNotifierProvider(create: (_) => InventoryProvider()),
          ChangeNotifierProvider(create: (_) => OrdersProvider()),
          ChangeNotifierProvider(create: (_) => PosProvider()),
        ],
        child: const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(body: WorkbenchScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap the PharmaSys purchase invoice to inspect full details.
    await tester.tap(find.textContaining('INV-909'));
    await tester.pumpAndSettle();
    expect(find.text('شركة ابن سينا فارما'), findsOneWidget);
    expect(find.text('01099887766'), findsOneWidget);
    expect(find.text('أحمد علي'), findsOneWidget);
    expect(find.text('بانادول إكسترا'), findsOneWidget);
    expect(find.textContaining('B-77'), findsOneWidget);
    expect(find.textContaining('50.00 ج.م'), findsWidgets);
    await tester.tap(find.text('إغلاق'));
    await tester.pumpAndSettle();

    // Tap the historical PharmaFly purchase invoice.
    await tester.tap(find.textContaining('110814'));
    await tester.pumpAndSettle();
    expect(find.text('فارما أوفرسيز'), findsOneWidget);
    expect(find.textContaining('تصدير المشتريات من فارمافلاي'), findsOneWidget);
    await tester.tap(find.text('إغلاق'));
    await tester.pumpAndSettle();

    // Switch to reports tab and verify Arabic document labels (no raw pharmafly_sale key).
    await tester.ensureVisible(find.text('تقارير'));
    await tester.tap(find.text('تقارير'));
    await tester.pumpAndSettle();
    expect(find.text('pharmafly_sale'), findsNothing);
    expect(find.text('فاتورة بيع (فارمافلاي)'), findsOneWidget);
    expect(find.text('فاتورة شراء (فارمافلاي)'), findsOneWidget);

    // Switch to suppliers tab and verify raw UUID is hidden.
    await tester.ensureVisible(find.text('الموردون'));
    await tester.tap(find.text('الموردون'));
    await tester.pumpAndSettle();
    expect(find.textContaining('sup-uuid-1234567890'), findsNothing);
    expect(find.text('شركة ابن سينا فارما'), findsOneWidget);
  });

  test('InvoiceOcrService compresses large images and returns Arabic offline error', () async {
    final huge = img.Image(width: 2600, height: 1800);
    final rawPng = Uint8List.fromList(img.encodePng(huge));
    // Ensure a >900 KB input if PNG of solid color is tiny: encode BMP (~14 MB, < 15 MB limit).
    final rawBmp = Uint8List.fromList(img.encodeBmp(huge));
    expect(rawBmp.length, greaterThan(900 * 1024));
    expect(rawBmp.length, lessThan(15 * 1024 * 1024));

    final prepared = await InvoiceOcrService.prepareImageForOcr('receipt.bmp', rawBmp);
    expect(prepared.mimeType, 'image/jpeg');
    final outDecoded = img.decodeImage(prepared.bytes)!;
    expect(outDecoded.width, 2000);
    expect(prepared.bytes.length, lessThan(rawBmp.length));
    expect(rawPng.isNotEmpty, isTrue);

    SupabaseService.instance.client = null;
    await expectLater(
      InvoiceOcrService.parseInvoiceImage(
        fileName: 'receipt.jpg',
        bytes: prepared.bytes,
        mode: SmartImportMode.vendorInvoice,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('قراءة الصور بالذكاء الاصطناعي محتاجة اتصال بالإنترنت'),
        ),
      ),
    );
  });

  testWidgets('Ctrl+F focuses inventory search on Inventory tab and opens POS from Dashboard', (
    tester,
  ) async {
    final env = await _makeEnv();
    await env.repo.saveProduct({
      'id': 'p1',
      'name': 'أموكسيل 500',
      'price_minor': 2500,
      'pack_units': 1,
    });
    await env.db.put('product', {
      ...env.repo.products.single.data,
      'batches': [
        {'id': 'b1', 'quantity': 5, 'expiry_date': '2024-01-31'},
      ],
    });
    await env.repo.reload();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      SupabaseService.instance.repository = null;
      env.session.dispose();
      env.repo.dispose();
      await env.db.close();
    });

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppProvider()),
          ChangeNotifierProvider.value(value: env.session),
        ],
        child: const PharmaSysApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Navigate to Inventory (index 3)
    await tester.tap(find.text('الأدوية والمخزن').first);
    await tester.pumpAndSettle();

    // Press Ctrl+F -> stays on Inventory and focuses inventory-search.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('inventory-search')), findsOneWidget);
    final invField = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('inventory-search')),
        matching: find.byType(EditableText),
      ),
    );
    expect(invField.focusNode.hasFocus, isTrue);

    // Open Expiry tab and check search + expired filter exist and work.
    await tester.tap(find.textContaining('تقرير انتهاء الصلاحية'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('expiry-search')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('expiry-filter-expired')));
    await tester.pumpAndSettle();
    expect(find.textContaining('أموكسيل 500'), findsWidgets);

    // Go back to Dashboard (index 0) and press Ctrl+F -> opens POS.
    await tester.tap(find.text('لوحة التحكم').first);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pos-search')), findsOneWidget);
  });
}
