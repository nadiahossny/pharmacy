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
  for (final signedIn in [false, true]) {
    for (final width in [360.0, 1280.0]) {
      // The app is Arabic-only now (locale is forced to ar).
      for (final ar in [true]) {
        for (final scale in [1.0, 2.0]) {
          testWidgets(
            'First page signedIn=$signedIn width=$width ar=$ar scale=$scale',
            (tester) async {
              SharedPreferences.setMockInitialValues({
                'language_code': ar ? 'ar' : 'en',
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
                Vault(SecretKey(List.filled(32, 7))),
              );
              final repo = PharmacyRepository(
                db,
                actorId: 'review',
                deviceId: 'counter',
                counter: true,
                owner: true,
              );
              if (signedIn) {
                for (var i = 0; i < 6; i++) {
                  await repo.saveProduct({
                    'id': 'fixture-$i',
                    'name': 'Review product ${i + 1}',
                    'name_ar': 'صنف للمراجعة ${i + 1}',
                    'barcode': '62200000$i',
                    'price_minor': 1500 + i * 500,
                    'pack_units': 1,
                  });
                  await db.put('product', {
                    ...repo.products.last.data,
                    'batches': [
                      {
                        'id': 'batch-$i',
                        'quantity': i * 4,
                        'expiry_date': '2030-12-31',
                      },
                    ],
                  });
                  await repo.reload();
                }
              }
              final session = SessionController()..demo = signedIn;
              if (signedIn) session.repository = repo;
              SupabaseService.instance.repository = signedIn ? repo : null;
              final boundary = GlobalKey();
              await tester.pumpWidget(
                MultiProvider(
                  providers: [
                    ChangeNotifierProvider(create: (_) => AppProvider()),
                    ChangeNotifierProvider.value(value: session),
                  ],
                  child: RepaintBoundary(
                    key: boundary,
                    child: const PharmaSysApp(),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              if (!signedIn) {
                final panel = tester.getRect(
                  find.byKey(const ValueKey('sign-in-panel')),
                );
                expect(panel.left, greaterThanOrEqualTo(16));
                expect(panel.right, lessThanOrEqualTo(width - 16));
                final fields = find.byType(TextField);
                expect(fields.evaluate().length, greaterThanOrEqualTo(2));
                final first = tester.getRect(fields.first);
                for (var i = 1; i < fields.evaluate().length; i++) {
                  final rect = tester.getRect(fields.at(i));
                  expect(rect.left, closeTo(first.left, .1));
                  expect(rect.right, closeTo(first.right, .1));
                }
              } else {
                final scroll = tester.getRect(
                  find.byKey(const ValueKey('dashboard-scroll')),
                );
                final heading = tester.getRect(
                  find.byKey(const ValueKey('dashboard-heading')),
                );
                expect(
                  ar
                      ? scroll.right - heading.right
                      : heading.left - scroll.left,
                  closeTo(width < 600 ? 16 : 24, .1),
                );
              }
              if (ar && scale == 1) {
                await tester.runAsync(() async {
                  final image =
                      await (boundary.currentContext!.findRenderObject()
                              as RenderRepaintBoundary)
                          .toImage();
                  final data = await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  );
                  await Directory('build/review/apms').create(recursive: true);
                  await File(
                    'build/review/apms/${signedIn ? 'dashboard' : 'sign-in'}-${width.toInt()}.png',
                  ).writeAsBytes(data!.buffer.asUint8List());
                  image.dispose();
                });
              }
              if (signedIn) {
                final search = find.byType(TextField).first;
                await tester.ensureVisible(search);
                await tester.enterText(search, 'no-such-product');
                await tester.pumpAndSettle();
                expect(
                  find.text(
                    ar
                        ? 'مفيش أصناف بالبحث ده. جرّب اسم أو باركود تاني.'
                        : 'No matching products. Try another name or barcode.',
                  ),
                  findsOneWidget,
                );
                await tester.enterText(search, '622000000');
                await tester.pumpAndSettle();
                expect(
                  find.text(ar ? 'صنف للمراجعة 1' : 'Review product 1'),
                  findsOneWidget,
                );
              } else {
                final configure = find.text(
                  ar ? 'إعداد السحابة' : 'Cloud Setup',
                );
                await tester.ensureVisible(configure);
                await tester.pumpAndSettle();
                expect(configure.hitTestable(), findsOneWidget);
              }
              expect(tester.takeException(), isNull);
              await tester.pumpWidget(const SizedBox());
              await tester.pumpAndSettle();
              SupabaseService.instance.repository = null;
              session.dispose();
              repo.dispose();
              await db.close();
            },
          );
        }
      }
    }
  }
}
