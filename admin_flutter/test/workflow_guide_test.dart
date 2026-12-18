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
import 'package:admin_flutter/core/workflow_guide.dart';
import 'package:admin_flutter/core/data_transfer_guide.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/views/workflow_guide_screen.dart';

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
  Future<PharmacyRepository> start(
    WidgetTester tester, {
    double width = 1280,
    bool arabic = true,
    double scale = 1,
    bool owner = true,
    bool counter = true,
  }) async {
    SharedPreferences.setMockInitialValues({
      'language_code': arabic ? 'ar' : 'en',
    });
    tester.view.physicalSize = Size(width, 1100);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 9))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'guide-review',
      deviceId: 'review',
      owner: owner,
      counter: counter,
    );
    final session = SessionController()
      ..repository = repo
      ..demo = true;
    SupabaseService.instance.repository = repo;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      SupabaseService.instance.repository = null;
      session.dispose();
      repo.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppProvider()),
          ChangeNotifierProvider.value(value: session),
        ],
        child: const RepaintBoundary(
          key: ValueKey('guide-capture'),
          child: PharmaSysApp(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-workflow-guide')));
    await tester.pumpAndSettle();
    return repo;
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('guide-capture')),
      );
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory('build/review/guide').create(recursive: true);
      await File(
        'build/review/guide/$name.png',
      ).writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    });
  }

  for (final width in [360.0, 1280.0]) {
    // The app is Arabic-only now (locale is forced to ar).
    for (final arabic in [true]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Walkthrough width=$width arabic=$arabic scale=$scale', (
          tester,
        ) async {
          final repo = await start(
            tester,
            width: width,
            arabic: arabic,
            scale: scale,
          );
          expect(find.byType(WorkflowGuideScreen), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (arabic && scale == 1) {
            await capture(tester, 'walkthrough-${width.toInt()}');
          }
          await tapVisible(
            tester,
            find.byKey(const ValueKey('guide-understood')),
          );
          expect(
            tester
                .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('guide-understood')),
                )
                .value,
            isTrue,
          );
          await tapVisible(tester, find.byKey(const ValueKey('guide-next')));
          expect(
            tester
                .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('guide-understood')),
                )
                .value,
            isFalse,
          );
          await tapVisible(
            tester,
            find.byKey(const ValueKey('guide-previous')),
          );
          expect(
            tester
                .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('guide-understood')),
                )
                .value,
            isTrue,
          );

          await tester.tap(find.text(arabic ? 'شرح الأزرار' : 'Button guide'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('guide-search')),
            'no-such-button',
          );
          await tester.pumpAndSettle();
          expect(
            find.text(
              arabic
                  ? 'مفيش زر بالبحث ده. جرّب كلمة تانية.'
                  : 'No matching buttons. Try another word.',
            ),
            findsOneWidget,
          );
          await tester.enterText(
            find.byKey(const ValueKey('guide-search')),
            'مراجعة وحفظ مسودة',
          );
          await tester.pumpAndSettle();
          await tapVisible(
            tester,
            find.byKey(const ValueKey('help-save-draft')),
          );
          final difference = guideButtons
              .firstWhere((button) => button.id == 'save-draft')
              .difference
              .inLanguage(arabic);
          await tester.ensureVisible(find.text(difference));
          await tester.pumpAndSettle();
          expect(find.text(difference), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(arabic ? 'الداتا' : 'Data'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('guide-next')), findsNothing);
          expect(
            find.text(transferGuides.first.title.inLanguage(arabic)),
            findsWidgets,
          );
          final caution = transferGuides.first.caution.inLanguage(arabic);
          await tester.ensureVisible(find.text(caution));
          await tester.pumpAndSettle();
          expect(find.text(caution), findsOneWidget);
          await tapVisible(
            tester,
            find.byKey(const ValueKey('transfer-check-0')),
          );
          expect(
            tester
                .widget<CheckboxListTile>(
                  find.byKey(const ValueKey('transfer-check-0')),
                )
                .value,
            isTrue,
          );
          if (arabic && width == 1280 && scale == 1) {
            await tester.ensureVisible(
              find.byKey(const ValueKey('transfer-type')),
            );
            await tester.pumpAndSettle();
            await capture(tester, 'data-transfer-1280');
          }
          expect(tester.takeException(), isNull);
          // Reading, search, navigation through the tutorial and checkmarks do not write operations.
          expect(await repo.db.queue(), isEmpty);
          expect(await repo.db.list('document'), isEmpty);
          expect(await repo.db.list('product'), isEmpty);
        });
      }
    }
  }

  testWidgets(
    'Guide opens the exact workbench tab without submitting an action',
    (tester) async {
      final repo = await start(tester);
      await tester.tap(find.byKey(const ValueKey('guide-task')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('أستلم بضاعة').last);
      await tester.pumpAndSettle();
      await tapVisible(tester, find.widgetWithText(ChoiceChip, '5'));
      await capture(tester, 'receive-button');
      await tapVisible(tester, find.byKey(const ValueKey('open-receive')));
      expect(find.byType(WorkflowGuideScreen), findsNothing);
      expect(
        DefaultTabController.of(
          tester.element(find.byType(TabBar).first),
        ).index,
        1,
      );
      expect(await repo.db.queue(), isEmpty);
      expect(await repo.db.list('document'), isEmpty);
      // Reopening the guide and choosing a tab must work even after the user changes tabs manually.
      await tester.tap(find.text('الفواتير').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-workflow-guide')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('guide-task')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('أستلم بضاعة').last);
      await tester.pumpAndSettle();
      await tapVisible(tester, find.widgetWithText(ChoiceChip, '5'));
      await tapVisible(tester, find.byKey(const ValueKey('open-receive')));
      expect(
        DefaultTabController.of(
          tester.element(find.byType(TabBar).first),
        ).index,
        1,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Staff remote guide explains restrictions and resolves role-specific tab positions',
    (tester) async {
      final repo = await start(tester, owner: false, counter: false);
      await tester.tap(find.text('شرح الأزرار'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('guide-search')),
        'استلام',
      );
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const ValueKey('help-receive')));
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const ValueKey('open-receive')))
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const ValueKey('guide-search')),
        'مزامنة',
      );
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const ValueKey('help-sync')));
      await tapVisible(tester, find.byKey(const ValueKey('open-sync')));
      // Staff have no suppliers/imports/reports tabs, so sync is index 3 instead of 6.
      expect(
        DefaultTabController.of(
          tester.element(find.byType(TabBar).first),
        ).index,
        3,
      );
      expect(await repo.db.queue(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Transfer checklist is separate per type and opens owner import tab',
    (tester) async {
      final repo = await start(tester);
      await tester.tap(find.text('الداتا'));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const ValueKey('transfer-check-0')));
      await tapVisible(tester, find.byKey(const ValueKey('transfer-type')));
      await tester.tap(find.text('قائمة الأصناف والباركود').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('transfer-check-0')),
            )
            .value,
        isFalse,
      );
      await tapVisible(tester, find.byKey(const ValueKey('transfer-check-0')));
      await tapVisible(tester, find.byKey(const ValueKey('transfer-reset')));
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('transfer-check-0')),
            )
            .value,
        isFalse,
      );
      await tapVisible(tester, find.byKey(const ValueKey('transfer-type')));
      await tester.tap(find.text('تقرير مبيعات قديم').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('transfer-check-0')),
            )
            .value,
        isTrue,
      );
      await tapVisible(
        tester,
        find.byKey(const ValueKey('transfer-open-import')),
      );
      expect(
        DefaultTabController.of(
          tester.element(find.byType(TabBar).first),
        ).index,
        4,
      );
      expect(await repo.db.queue(), isEmpty);
      expect(await repo.db.list('document'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Staff can read transfer instructions but cannot open owner import',
    (tester) async {
      final repo = await start(tester, owner: false, counter: false);
      await tester.tap(find.text('الداتا'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('transfer-open-import')),
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('transfer-open-import')),
            )
            .onPressed,
        isNull,
      );
      expect(await repo.db.queue(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
