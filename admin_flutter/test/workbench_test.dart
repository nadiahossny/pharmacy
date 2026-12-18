import 'dart:io';
import 'dart:ui' as ui;
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:admin_flutter/main.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/services/receipt_service.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/views/purchase_invoice_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader('Cairo')
      ..addFont(rootBundle.load('assets/fonts/Cairo.ttf'));
    await fonts.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final width in [1280.0, 390.0]) {
    testWidgets('Owner workbench and navigation at width $width', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'language_code': 'ar'});
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 3))),
      );
      final repo = PharmacyRepository(
        db,
        actorId: 'review',
        deviceId: 'counter',
        counter: true,
        owner: true,
      );
      await repo.saveProduct({
        'id': 'review-product',
        'name': 'Review product — fixture',
        'price_minor': 100,
        'pack_units': 20,
      });
      await db.put('product', {
        ...repo.products.single.data,
        'batches': [
          {'id': 'fixture-batch', 'quantity': 100, 'expiry_date': '2030-12-31'},
        ],
      });
      await repo.reload();
      final session = SessionController()
        ..repository = repo
        ..demo = true;
      SupabaseService.instance.repository = repo;
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppProvider()),
            ChangeNotifierProvider.value(value: session),
          ],
          child: RepaintBoundary(key: boundary, child: const PharmaSysApp()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(
        width >= 1000
            ? find.byKey(const ValueKey('advanced-navigation'))
            : find.text('المزيد').last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('الفواتير والإدارة').last);
      await tester.pumpAndSettle();
      expect(find.text('إضافة صنف'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('النواقص').first);
      await tester.pumpAndSettle();
      expect(find.text('Review product — fixture'), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsWidgets);
      await tester.tap(find.text('الفواتير').first);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('build/review').create(recursive: true);
        await File(
          'build/review/workbench-${width.toInt()}.png',
        ).writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      SupabaseService.instance.repository = null;
      await db.close();
      repo.dispose();
      session.dispose();
    });
  }
  test('Arabic receipt PDF builds offline at 58 and 80 mm', () async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 2))),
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
      'name': 'صنف تجريبي',
      'price_minor': 100,
      'pack_units': 1,
    });
    await repo.saveSupplier({'id': 's', 'name': 'مورد تجريبي'});
    await repo.receivePurchase({
      'id': repo.uuid(),
      'party_id': 's',
      'reference': 'test',
      'discount_minor': 0,
      'paid_minor': 0,
      'lines': [
        {
          'product_id': 'p',
          'quantity': 5,
          'bonus': 0,
          'unit_price_minor': 50,
          'discount_minor': 0,
          'batch_number': 'B1',
          'expiry_date': '2030-01-01',
        },
      ],
    });
    final d = await repo.postSale(
      id: repo.uuid(),
      lines: [const SaleLine('p', 2, 100)],
      invoiceDiscount: 1,
      paid: 199,
      method: 'cash',
    );
    for (final width in [58.0, 80.0]) {
      final bytes = await ReceiptService.buildOrderReceipt(
        order: SupabaseService.instance.orderFromDocument(d),
        pharmacyName: 'صيدلية الاختبار',
        pharmacyPhone: '',
        pharmacyAddress: '',
        currency: 'EGP',
        paperWidth: width,
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      expect(bytes.length, greaterThan(1000));
    }
    await db.close();
    repo.dispose();
  });
  test('Ctrl+B purchase invoice formula and expiry normalization', () {
    final regular = PurchaseInvoiceLineState()
      ..selectProduct(
        Product({
          'id': 'p-reg',
          'name': 'Local item',
          'pack_units': 2,
          'price_minor': 5000, // 50 EGP per unit => 100 EGP per box of 2
        }),
      )
      ..boxesCtrl.text = '3'
      ..partsCtrl.text = '1'
      ..bonusCtrl.text = '1'
      ..taxCtrl.text = '5'
      ..discountCtrl.text = '20'
      ..extraDiscountCtrl.text = '0'
      ..expiryCtrl.text = '06/30';
    // Sequential compounding: 100 × 0.80 × 1.00 × 1.05 = 84 EGP per box.
    // 3 boxes + 1 part = 3.5 boxes => 294 EGP (29400 piastres).
    expect(regular.expectedBoxCostEgp, closeTo(84.0, 1e-6));
    expect(regular.expectedLineTotalMinor, 29400);
    expect(regular.purchasedBaseUnits, 7);
    expect(regular.normalizedExpiry(), '2030-06-30');

    final special = PurchaseInvoiceLineState()
      ..selectProduct(
        Product({
          'id': 'p-spec',
          'name': 'Imported item',
          'pack_units': 1,
          'price_minor': 10000, // 100 EGP per box
          'pricing_category': 'special',
        }),
      )
      ..boxesCtrl.text = '1'
      ..taxCtrl.text = '0'
      ..discountCtrl.text = '15';
    // Special category sets the extra discount to 2%:
    // 100 × 0.85 × 0.98 = 83.30 EGP.
    expect(special.category, PurchaseItemCategory.special);
    expect(special.extraDiscountPct, 2.0);
    expect(special.expectedBoxCostEgp, closeTo(83.30, 1e-6));

    final other = PurchaseInvoiceLineState()
      ..selectProduct(
        Product({
          'id': 'p-oth',
          'name': 'Zero discount item',
          'pack_units': 1,
          'price_minor': 10000,
          'pricing_category': 'other',
        }),
      )
      ..boxesCtrl.text = '1'
      ..taxCtrl.text = '5';
    // Other category sets discounts to 0 => 100 × 1.05 = 105 EGP.
    expect(other.category, PurchaseItemCategory.other);
    expect(other.expectedBoxCostEgp, closeTo(105.0, 1e-6));

    regular.dispose();
    special.dispose();
    other.dispose();
  });
}
