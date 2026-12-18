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
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmafly_preview.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/local_reports.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/views/pos_screen.dart';
import 'package:admin_flutter/views/shortages_screen.dart';
import 'package:admin_flutter/views/reports_screen.dart';
import 'package:admin_flutter/views/product_movement_screen.dart';
import 'package:admin_flutter/widgets/pharmacy_shortcuts.dart';
import 'package:admin_flutter/widgets/report_table.dart';

void main() {
  setUpAll(() async {
    await (FontLoader(
      'Cairo',
    )..addFont(rootBundle.load('assets/fonts/Cairo.ttf'))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    await Directory('build/review/daily-workflow').create(recursive: true);
  });
  for (final width in [360.0, 1280.0]) {
    // The app is Arabic-only now (locale is forced to ar).
    for (final arabic in [true]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'Daily workflow layouts width=$width ar=$arabic scale=$scale',
          (tester) async {
            SharedPreferences.setMockInitialValues({
              'language_code': arabic ? 'ar' : 'en',
            });
            tester.view.physicalSize = Size(width, 1000);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final db = LocalDatabase(
              NativeDatabase.memory(),
              Vault(SecretKey(List.filled(32, 3))),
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
            await repo.receiveStock(
              id: repo.uuid(),
              productId: 'p',
              quantity: 5,
              unitSize: 2,
              expiry: '2030-01-31',
            );
            await repo.saveDraft({
              'id': repo.uuid(),
              'type': 'shortage_request',
              'name': 'AUGMENTIN 1G 14TAB',
              'code': '1060',
              'requested': 1.5,
              'supplier': 'Supplier',
            });
            SupabaseService.instance.repository = repo;
            final session = SessionController()
              ..repository = repo
              ..demo = true;
            final inventory = InventoryProvider();
            await inventory.loadMedicines();
            final pos = PosProvider()..addToCart(inventory.medicines.single);
            await PharmaflyPreview.saveLocal(
              db,
              LegacyReport({
                'id': 'preview-fixture',
                'name': 'Fixture shortage report',
                'kind': 'shortages',
                'as_of': '2026-10-26',
                'headers': [
                  '',
                  'الكود',
                  'الاسم',
                  'المطلوب',
                  'ط',
                  'السعر',
                  '',
                  'الموجود',
                  'المتوسط',
                  'المورد',
                  'ملاحظات',
                  'ن',
                  'اخر شراء',
                  'نسبة خصم اخر شراء',
                  '',
                ],
                'rows': [
                  [
                    '',
                    '1060',
                    'Preview shortage',
                    '1.5',
                    '',
                    '210',
                    '',
                    '3.5',
                    '',
                    'Supplier',
                    '',
                    '',
                    '',
                    '',
                    '',
                  ],
                ],
              }),
            );
            final store = LocalReports.of(repo);
            await store.ready;
            final app = AppProvider();
            for (final screen in [
              const PosScreen(),
              const ShortagesScreen(),
              const ReportsScreen(),
              const ProductMovementScreen(productId: 'p'),
            ]) {
              final boundary = GlobalKey();
              await tester.pumpWidget(
                MultiProvider(
                  providers: [
                    ChangeNotifierProvider.value(value: app),
                    ChangeNotifierProvider.value(value: session),
                    ChangeNotifierProvider.value(value: inventory),
                    ChangeNotifierProvider.value(value: pos),
                  ],
                  child: MaterialApp(
                    theme: AppTheme.light(),
                    home: Directionality(
                      textDirection: arabic
                          ? TextDirection.rtl
                          : TextDirection.ltr,
                      child: RepaintBoundary(
                        key: boundary,
                        child: Scaffold(
                          body: PharmacyShortcuts(
                            navigate: (_) {},
                            child: screen,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expect(
                tester.takeException(),
                isNull,
                reason: '${screen.runtimeType}',
              );
              if (screen is PosScreen &&
                  find.byType(Tab).evaluate().isNotEmpty) {
                await tester.tap(find.byType(Tab).last);
                await tester.pumpAndSettle();
                expect(tester.takeException(), isNull);
              }
              if (screen is ShortagesScreen) {
                final pending = (await db.queue()).length;
                // The automatic report is the first tab now; manual
                // PharmaFly requests live on the second tab.
                await tester.tap(find.byType(Tab).last);
                await tester.pumpAndSettle();
                final localRow = find.ancestor(
                  of: find.text('Preview shortage'),
                  matching: find.byType(Card),
                );
                await tester.ensureVisible(localRow);
                final editLocal = find.descendant(
                  of: localRow,
                  matching: find.byType(OutlinedButton),
                );
                await tester.ensureVisible(editLocal);
                await tester.pumpAndSettle();
                await tester.tap(editLocal);
                await tester.pumpAndSettle();
                await tester.enterText(
                  find.byKey(const ValueKey('shortage-requested')),
                  '2.5',
                );
                await tester.ensureVisible(
                  find.byKey(const ValueKey('save-shortage')),
                );
                await tester.tap(find.byKey(const ValueKey('save-shortage')));
                await tester.pumpAndSettle();
                expect((await db.queue()).length, pending);
                expect(repo.products.single.stock, 10);
                expect(
                  store.shortageEdits['preview-fixture:row:2']!['requested'],
                  2.5,
                );
                await tester.ensureVisible(
                  find.byKey(const ValueKey('add-shortage')),
                );
                await tester.tap(find.byKey(const ValueKey('add-shortage')));
                await tester.pumpAndSettle();
                expect(tester.takeException(), isNull);
                await tester.enterText(
                  find.byKey(const ValueKey('shortage-name')),
                  'Unlisted shortage',
                );
                await tester.enterText(
                  find.byKey(const ValueKey('shortage-requested')),
                  '2.5',
                );
                await tester.ensureVisible(
                  find.byKey(const ValueKey('save-shortage')),
                );
                await tester.tap(find.byKey(const ValueKey('save-shortage')));
                await tester.pumpAndSettle();
                expect(tester.takeException(), isNull);
                expect(
                  repo.drafts.any(
                    (d) =>
                        d['name'] == 'Unlisted shortage' &&
                        d['requested'] == 2.5,
                  ),
                  true,
                );
              }
              if (screen is ReportsScreen) {
                final kind = find.byType(
                  DropdownButtonFormField<LegacyReportKind>,
                );
                await tester.ensureVisible(kind);
                await tester.tap(kind);
                await tester.pumpAndSettle();
                await tester.tap(
                  find.text(arabic ? 'النواقص' : 'Shortages').last,
                );
                await tester.pumpAndSettle();
                final source = find.byType(DropdownButtonFormField<bool>);
                await tester.ensureVisible(source);
                await tester.tap(source);
                await tester.pumpAndSettle();
                await tester.tap(
                  find
                      .text(
                        arabic
                            ? 'ملفات فارمافلاي (معاينة بس)'
                            : 'PharmaFly files (preview only)',
                      )
                      .last,
                );
                await tester.pumpAndSettle();
                expect(tester.takeException(), isNull);
                expect(find.byType(ReportTable), findsOneWidget);
              }
              if (arabic && scale == 1) {
                await tester.runAsync(() async {
                  final image =
                      await (boundary.currentContext!.findRenderObject()
                              as RenderRepaintBoundary)
                          .toImage();
                  final data = await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  );
                  await File(
                    'build/review/daily-workflow/${screen.runtimeType}-${width.toInt()}.png',
                  ).writeAsBytes(data!.buffer.asUint8List());
                  image.dispose();
                });
              }
              await tester.pumpWidget(const SizedBox());
              await tester.pumpAndSettle();
            }
            inventory.dispose();
            pos.dispose();
            app.dispose();
            session.dispose();
            SupabaseService.instance.repository = null;
            repo.dispose();
            await db.close();
          },
        );
      }
    }
  }
}
