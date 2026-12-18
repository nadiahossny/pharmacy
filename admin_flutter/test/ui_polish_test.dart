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
import 'package:admin_flutter/core/constants.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/orders_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/views/settings_screen.dart';
import 'package:admin_flutter/views/pos_screen.dart';
import 'package:admin_flutter/views/workbench_screen.dart';
import 'package:admin_flutter/views/dashboard_screen.dart';
import 'package:admin_flutter/views/inventory_screen.dart';
import 'package:admin_flutter/views/customers_screen.dart';
import 'package:admin_flutter/widgets/app_layout.dart';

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
  double contrast(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    return ((x > y ? x : y) + .05) / ((x < y ? x : y) + .05);
  }

  test('semantic palette has accessible text, control borders and focus', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final c = theme.colorScheme;
      for (final pair in [
        [c.primary, c.onPrimary],
        [c.surface, c.onSurface],
        [theme.scaffoldBackgroundColor, c.onSurfaceVariant],
        [c.secondaryContainer, c.onSecondaryContainer],
        [c.primaryContainer, c.onPrimaryContainer],
        [c.errorContainer, c.onErrorContainer],
      ]) {
        expect(contrast(pair[0], pair[1]), greaterThanOrEqualTo(4.5));
      }
      expect(contrast(c.outline, c.surface), greaterThanOrEqualTo(3));
      expect(
        contrast(c.primary, theme.scaffoldBackgroundColor),
        greaterThanOrEqualTo(3),
      );
      expect(
        theme.filledButtonTheme.style!.minimumSize!.resolve({})!.height,
        greaterThanOrEqualTo(48),
      );
      final focused = theme.filledButtonTheme.style!.side!.resolve({
        WidgetState.focused,
      })!;
      expect(contrast(focused.color, c.primary), greaterThanOrEqualTo(3));
      expect(
        contrast(
          theme.elevatedButtonTheme.style!.side!.resolve({
            WidgetState.focused,
          })!.color,
          c.primary,
        ),
        greaterThanOrEqualTo(3),
      );
    }
    expect(AppColors.primary, const Color(0xFF0F2942));
  });
  for (final width in [360.0, 390.0, 768.0, 960.0, 1280.0, 1600.0]) {
    for (final dark in [false, true]) {
      for (final ar in [false, true]) {
        for (final scale in [1.0, 2.0]) {
          testWidgets('settings $width dark=$dark ar=$ar scale=$scale', (
            tester,
          ) async {
            SharedPreferences.setMockInitialValues({
              'language_code': ar ? 'ar' : 'en',
              'is_dark_mode': dark,
            });
            tester.view.physicalSize = Size(width, 1100);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final boundary = GlobalKey();
            await tester.pumpWidget(
              MultiProvider(
                providers: [
                  ChangeNotifierProvider(create: (_) => AppProvider()),
                  ChangeNotifierProvider(create: (_) => SessionController()),
                ],
                child: MaterialApp(
                  theme: dark ? AppTheme.dark() : AppTheme.light(),
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: Size(width, 1100),
                      textScaler: TextScaler.linear(scale),
                    ),
                    child: Directionality(
                      textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
                      child: RepaintBoundary(
                        key: boundary,
                        child: const Scaffold(body: SettingsScreen()),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final save = find.byKey(const ValueKey('save-profile'));
            await tester.ensureVisible(save);
            await tester.pumpAndSettle();
            expect(tester.getSize(save).height, greaterThanOrEqualTo(48));
            final url = tester
                .widgetList<TextField>(find.byType(TextField))
                .first;
            expect(url.textDirection, TextDirection.ltr);
            if (ar && scale == 1 && [390.0, 1280.0].contains(width)) {
              await tester.drag(
                find.byType(SingleChildScrollView).first,
                const Offset(0, 2000),
              );
              await tester.pumpAndSettle();
              await tester.runAsync(() async {
                final image =
                    await (boundary.currentContext!.findRenderObject()
                            as RenderRepaintBoundary)
                        .toImage();
                final data = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                await Directory('build/review/ui').create(recursive: true);
                await File(
                  'build/review/ui/settings-${width.toInt()}-${dark ? 'dark' : 'light'}.png',
                ).writeAsBytes(data!.buffer.asUint8List());
                image.dispose();
              });
            }
            await tester.pumpWidget(const SizedBox());
          });
        }
      }
    }
    for (final scale in [1.0, 2.0]) {
      testWidgets('operational screens at $width Arabic scale=$scale', (
        tester,
      ) async {
        final dark = width == 390 || (width == 1280 && scale == 2);
        SharedPreferences.setMockInitialValues({
          'language_code': 'ar',
          'is_dark_mode': dark,
        });
        tester.view.physicalSize = Size(width, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final db = LocalDatabase(
          NativeDatabase.memory(),
          Vault(SecretKey(List.filled(32, 4))),
        );
        final repo = PharmacyRepository(
          db,
          actorId: 'review',
          deviceId: 'counter',
          counter: true,
          owner: true,
        );
        await repo.saveProduct({
          'id': 'sample',
          'name': 'Long medicine name 500 mg',
          'name_ar': 'صنف للمراجعة فقط',
          'price_minor': 100,
          'pack_units': 20,
        });
        await db.put('product', {
          ...repo.products.single.data,
          'batches': [
            {
              'id': 'sample-batch',
              'quantity': 200,
              'expiry_date': '2030-12-31',
            },
          ],
        });
        await repo.reload();
        final session = SessionController()
          ..repository = repo
          ..demo = true;
        SupabaseService.instance.repository = repo;
        final medicine =
            (await SupabaseService.instance.fetchMedicines()).single;
        for (final screen in <Widget>[
          DashboardScreen(onNavigate: (_) {}),
          const PosScreen(),
          const WorkbenchScreen(),
          InventoryScreen(onManageCatalog: () {}),
          const CustomersScreen(),
        ]) {
          await tester.pumpWidget(
            MultiProvider(
              providers: [
                ChangeNotifierProvider(create: (_) => AppProvider()),
                ChangeNotifierProvider.value(value: session),
                ChangeNotifierProvider(create: (_) => InventoryProvider()),
                ChangeNotifierProvider(create: (_) => OrdersProvider()),
                ChangeNotifierProvider(
                  create: (_) => PosProvider()..addToCart(medicine),
                ),
              ],
              child: MaterialApp(
                theme: dark ? AppTheme.dark() : AppTheme.light(),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 1100),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Directionality(
                    textDirection: TextDirection.rtl,
                    child: RepaintBoundary(
                      key: const ValueKey('operational-capture'),
                      child: Scaffold(body: screen),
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
            reason: '${screen.runtimeType} at $width',
          );
          if (screen is PosScreen) {
            if (find.byType(Tab).evaluate().isNotEmpty) {
              await tester.tap(find.byType(Tab).last);
            }
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: 'Populated checkout at $width',
            );
            if (width == 390 || width == 1280) {
              final boundary = tester.renderObject<RenderRepaintBoundary>(
                find.byKey(const ValueKey('operational-capture')),
              );
              await tester.runAsync(() async {
                final image = await boundary.toImage();
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                await File(
                  'build/review/ui/checkout-${width.toInt()}-${dark ? 'dark' : 'light'}-${(scale * 100).toInt()}.png',
                ).writeAsBytes(bytes!.buffer.asUint8List());
                image.dispose();
              });
            }
          }
          if (width == 1280 && scale == 1 && screen is! PosScreen) {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('operational-capture')),
            );
            await tester.runAsync(() async {
              final image = await boundary.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File(
                'build/review/ui/${screen.runtimeType}-1280-light.png',
              ).writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          if (screen is WorkbenchScreen) {
            await tester.tap(find.text('إضافة صنف').first);
            // The initiating command remains busy until the dialog is dismissed.
            await tester.pump(const Duration(milliseconds: 400));
            await tester.pump(const Duration(milliseconds: 400));
            expect(
              tester.takeException(),
              isNull,
              reason: 'Product dialog at $width',
            );
            final cancel = find.text('إلغاء').last;
            await tester.ensureVisible(cancel);
            await tester.tap(cancel);
            await tester.pumpAndSettle();
          }
          if (screen is CustomersScreen) {
            await tester.tap(find.text('عميل جديد'));
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: 'Customer dialog at $width',
            );
            await tester.tap(find.text('إلغاء').last);
            await tester.pumpAndSettle();
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
        }
        SupabaseService.instance.repository = null;
        await db.close();
        repo.dispose();
        session.dispose();
      });
    }
  }
  testWidgets('action groups wrap and preserve touch size and focus', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: AppActionGroup(
              children: [
                FilledButton(
                  onPressed: () {},
                  child: const Text('Primary action with a long label'),
                ),
                OutlinedButton(
                  onPressed: () {},
                  child: const Text('Secondary'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(
      tester.getSize(find.byType(FilledButton)).height,
      greaterThanOrEqualTo(48),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
