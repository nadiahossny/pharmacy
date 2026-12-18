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
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/main.dart';
import 'package:admin_flutter/providers/app_provider.dart';

/// Laptop, PC and tablet (portrait + landscape): sale, purchase and shortage
/// screens render without overflow, and the checkout button is always on
/// screen without scrolling. Screenshots go to build/review/tablet.
void main() {
  setUpAll(() async {
    await (FontLoader('Cairo')
          ..addFont(rootBundle.load('assets/fonts/Cairo.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    await Directory('build/review/tablet').create(recursive: true);
  });
  const sizes = {
    'tablet-portrait': Size(800, 1280),
    'tablet-landscape': Size(1280, 800),
    'small-tablet-landscape': Size(1024, 600),
    'small-tablet-portrait': Size(600, 960),
    'laptop': Size(1366, 768),
    'pc': Size(1920, 1080),
  };
  for (final entry in sizes.entries) {
    testWidgets('tablet/laptop ${entry.key}', (tester) async {
      SharedPreferences.setMockInitialValues({'language_code': 'ar'});
      tester.view.physicalSize = entry.value;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 4))),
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
        'name': 'AUGMENTIN 1G 14TAB',
        'name_ar': 'أوجمنتين',
        'source_id': '1060',
        'price_minor': 10500,
        'pack_units': 2,
      });
      // Shortage rows: items that sold before and are now out or low.
      for (final (id, name, sup) in [
        ('s1', 'VOLTAREN 50MG 20TAB', 'Pharmaoverseas - فارما اوفر سيز - موزع'),
        ('s2', 'PANADOL EXTRA 24TAB', 'Ibn Sina Pharma'),
        ('s3', 'CONCOR 5MG 30TAB', 'United Company'),
      ]) {
        await repo.saveProduct({
          'id': id,
          'name': name,
          'source_id': id,
          'price_minor': 6400,
          'pack_units': 2,
          'primary_vendor': sup,
          'last_supplier': 'PHO',
          'min_stock_alert': 6,
          'min_stock_manual': true,
        });
      }
      await repo.receiveStock(
        id: repo.uuid(),
        productId: 'p',
        quantity: 20,
        unitSize: 1,
        expiry: '2030-01-31',
      );
      SupabaseService.instance.repository = repo;
      final session = SessionController()..repository = repo;
      final app = AppProvider();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: app),
            ChangeNotifierProvider.value(value: session),
          ],
          child: RepaintBoundary(child: const PharmaSysApp()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final view = Offset.zero & entry.value;

      Future<void> shot(String name) async {
        await tester.runAsync(() async {
          final ro = tester.renderObject(find.byType(RepaintBoundary).first)
              as RenderRepaintBoundary;
          final image = await ro.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('build/review/tablet/${entry.key}-$name.png')
              .writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }

      await shot('dashboard');

      // Purchase invoice (owner button on the dashboard).
      final purchase = find.textContaining('فاتورة مشتريات').first;
      await tester.ensureVisible(purchase);
      await tester.pumpAndSettle();
      await tester.tap(purchase);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'purchase');
      await shot('purchase');
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();

      // Sale: add an item, then the checkout button must be on screen.
      await tester.tap(find.byIcon(Icons.point_of_sale_rounded).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'pos');
      await tester.tap(find.text('AUGMENTIN 1G 14TAB').first);
      await tester.pumpAndSettle();
      final invoiceTab = find.textContaining('الفاتورة (');
      if (invoiceTab.evaluate().isNotEmpty) {
        await tester.tap(invoiceTab.first);
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull, reason: 'pos cart');
      final button = find.byKey(const ValueKey('review-checkout'));
      expect(button, findsOneWidget);
      expect(
        view.contains(tester.getCenter(button)),
        isTrue,
        reason: 'checkout button must be visible without scrolling',
      );
      await shot('pos');

      // Shortages.
      await tester.tap(find.byIcon(Icons.inventory_2_outlined).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'shortages');
      await shot('shortages');

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      session.dispose();
      SupabaseService.instance.repository = null;
      repo.dispose();
      await db.close();
    });
  }
}
