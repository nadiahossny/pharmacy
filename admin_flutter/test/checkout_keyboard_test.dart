import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:admin_flutter/core/app_theme.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/sale_discount.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/views/pos_screen.dart';
import 'package:admin_flutter/views/product_movement_screen.dart';
import 'package:admin_flutter/widgets/pharmacy_shortcuts.dart';

void main() {
  testWidgets(
    'keyboard selection, percentage discount, review escape and cross-route shortcuts preserve cart',
    (tester) async {
      SharedPreferences.setMockInitialValues({'language_code': 'ar'});
      tester.view.physicalSize = const Size(1280, 1000);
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
      Future<void> ctrl(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await ctrl(LogicalKeyboardKey.keyF);
      expect(navigation.last, 2);
      await ctrl(LogicalKeyboardKey.f3);
      expect(navigation.last, 7);
      await ctrl(LogicalKeyboardKey.keyI);
      expect(navigation.last, 3);
      await ctrl(LogicalKeyboardKey.keyM);
      expect(navigation.last, 9);
      await ctrl(LogicalKeyboardKey.keyF);
      await tester.enterText(
        find.byKey(const ValueKey('pos-search')),
        '14TAB aug',
      );
      await tester.pumpAndSettle();
      expect(pos.cart, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(pos.cart.length, 1);
      expect(repo.documents.length, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.f4);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('discount-value')), findsOneWidget);
      await tester.tap(find.byType(DropdownButtonFormField<DiscountMode>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نسبة %').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('discount-value')),
        '10',
      );
      await tester.tap(find.byKey(const ValueKey('apply-discount')));
      await tester.pumpAndSettle();
      expect(pos.cart.single.lineDiscount, 21);
      expect(tester.takeException(), isNull);
      // Shift+F4 opens invoice discount dialog
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f4);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.textContaining('خصم الفاتورة · Shift+F4'), findsWidgets);
      await tester.enterText(
        find.byKey(const ValueKey('discount-value')),
        '9',
      );
      await tester.tap(find.byKey(const ValueKey('apply-discount')));
      await tester.pumpAndSettle();
      expect(pos.discount, 9);
      // `-` button steps a 1-pack (2u) line down to 1 partial unit (1u)
      await tester.tap(find.byKey(const ValueKey('decrease-qty-0')));
      await tester.pumpAndSettle();
      expect(pos.cart.single.unitSize, 1);
      expect(pos.cart.single.quantity, 1);
      // `+` then `-` decrements partial quantity 2 -> 1
      await tester.tap(find.byKey(const ValueKey('increase-qty-0')));
      await tester.pumpAndSettle();
      expect(pos.cart.single.quantity, 2);
      await tester.tap(find.byKey(const ValueKey('decrease-qty-0')));
      await tester.pumpAndSettle();
      expect(pos.cart.single.quantity, 1);
      expect(pos.cart.single.unitSize, 1);
      await ctrl(LogicalKeyboardKey.enter);
      expect(find.byKey(const ValueKey('confirm-checkout')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('confirm-checkout')), findsNothing);
      expect(pos.cart.length, 1);
      expect(repo.documents.length, 1);
      await ctrl(LogicalKeyboardKey.keyH);
      expect(find.byType(ProductMovementScreen), findsOneWidget);
      await ctrl(LogicalKeyboardKey.keyS);
      expect(find.byType(ProductMovementScreen), findsNothing);
      expect(navigation.last, 2);
      expect(pos.cart.length, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      inventory.dispose();
      pos.dispose();
      session.dispose();
      app.dispose();
      SupabaseService.instance.repository = null;
      repo.dispose();
      await db.close();
    },
  );
}
