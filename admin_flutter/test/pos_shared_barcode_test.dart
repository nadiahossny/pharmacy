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

/// Two items sharing one barcode: the cashier must pick, never a silent guess.
void main() {
  testWidgets('POS scan of a shared barcode asks which item is sold', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'language_code': 'ar'});
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 7))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'counter',
      counter: true,
      owner: true,
    );
    for (final p in [
      {'id': 'a', 'name': 'PANADOL 500MG 24TAB'},
      {'id': 'b', 'name': 'PANADOL EXTRA 24TAB'},
    ]) {
      await repo.saveProduct({
        ...p,
        'pack_units': 1,
        'price_minor': 5000,
        'barcode': '6221025000017',
      });
      await repo.receiveStock(
        id: repo.uuid(),
        productId: p['id']!,
        quantity: 5,
        unitSize: 1,
        expiry: '2030-01-31',
      );
    }
    SupabaseService.instance.repository = repo;
    final session = SessionController()
      ..repository = repo
      ..demo = true;
    final inventory = InventoryProvider();
    await inventory.loadMedicines();
    expect(inventory.exactCodeMatches('06221025000017').length, 2);
    final pos = PosProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: session),
          ChangeNotifierProvider.value(value: AppProvider()),
          ChangeNotifierProvider.value(value: inventory),
          ChangeNotifierProvider.value(value: pos),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: PosScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final box = find.byKey(const ValueKey('pos-search'));
    await tester.tap(box);
    await tester.enterText(box, '6221025000017');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(pos.cart, isEmpty, reason: 'nothing added before the cashier picks');
    expect(find.byKey(const ValueKey('barcode-pick-b')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('barcode-pick-b')));
    await tester.pumpAndSettle();
    expect(pos.cart.single.medicine.id, 'b');
    expect(tester.takeException(), isNull);

    SupabaseService.instance.repository = null;
    repo.dispose();
    await db.close();
  });
}
