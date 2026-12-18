import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/views/pos_screen.dart';
import 'package:admin_flutter/widgets/pharmacy_shortcuts.dart';

void main() {
  for (final size in const [Size(360, 800), Size(390, 844), Size(1280, 900)]) {
  testWidgets(
    'scanner at ${size.width.toInt()}x${size.height.toInt()}: scan adds, rescan increments, unknown is refused',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language_code': 'ar'});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 6))),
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
        'pack_units': 2,
        'price_minor': 10500,
        'barcode': '6221025012345',
      });
      await repo.receiveStock(
        id: repo.uuid(),
        productId: 'p',
        quantity: 10,
        unitSize: 2,
        expiry: '2030-01-31',
      );
      SupabaseService.instance.repository = repo;
      final session = SessionController()
        ..repository = repo
        ..demo = true;
      final inventory = InventoryProvider();
      await inventory.loadMedicines();
      final pos = PosProvider();
      final app = AppProvider();
      final navigation = <int>[];
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: session),
            ChangeNotifierProvider.value(value: app),
            ChangeNotifierProvider.value(value: inventory),
            ChangeNotifierProvider.value(value: pos),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: PharmacyShortcuts(
                navigate: navigation.add,
                listenGlobally: true,
                child: const PosScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final box = find.byKey(const ValueKey('pos-search'));
      Future<void> scan(String code) async {
        await tester.tap(box);
        await tester.enterText(box, code);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }

      await scan('6221025012345');
      expect(pos.cart.length, 1);
      expect(pos.cart.single.quantity, 1);
      expect(tester.widget<TextField>(box).controller!.text, isEmpty);
      await scan('6221025012345');
      expect(pos.cart.length, 1, reason: 'same item scanned twice is one line');
      expect(pos.cart.single.quantity, 2);
      await scan('6229999999999');
      expect(pos.cart.single.quantity, 2, reason: 'unknown barcode adds nothing');
      expect(find.textContaining('مش متسجل'), findsOneWidget);
      expect(tester.widget<TextField>(box).controller!.text, isEmpty);
      expect(tester.takeException(), isNull);
      SupabaseService.instance.repository = null;
      repo.dispose();
      await db.close();
    },
  );
  }
}
