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

/// Phones: the whole shell (status strip, app bar, nav) must leave most of
/// the screen to the page, in portrait and in landscape, without overflow.
void main() {
  setUpAll(() async {
    await (FontLoader('Cairo')
          ..addFont(rootBundle.load('assets/fonts/Cairo.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    await Directory('build/review/phone').create(recursive: true);
  });
  const sizes = {
    'portrait': Size(390, 844),
    'landscape': Size(933, 427),
    'small': Size(360, 640),
  };
  for (final entry in sizes.entries) {
    testWidgets('phone shell ${entry.key}', (tester) async {
      SharedPreferences.setMockInitialValues({'language_code': 'ar'});
      tester.view.physicalSize = entry.value;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
      Future<void> shot(String name) async {
        await tester.runAsync(() async {
          final ro = tester.renderObject(find.byType(RepaintBoundary).first)
              as RenderRepaintBoundary;
          final image = await ro.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('build/review/phone/${entry.key}-$name.png')
              .writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }
      await shot('dashboard');
      for (final label in ['البيع', 'النواقص']) {
        final f = find.text(label);
        if (f.evaluate().isNotEmpty) {
          await tester.tap(f.last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: label);
          await shot(label == 'النواقص' ? 'shortages' : 'pos');
        }
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      session.dispose();
      SupabaseService.instance.repository = null;
      repo.dispose();
      await db.close();
    });
  }
}
