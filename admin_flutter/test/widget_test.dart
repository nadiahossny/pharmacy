import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:admin_flutter/main.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/providers/orders_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('PharmaSysApp smoke test', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AppProvider()),
          ChangeNotifierProvider(create: (_) => OrdersProvider()),
          ChangeNotifierProvider(create: (_) => InventoryProvider()),
          ChangeNotifierProvider(create: (_) => PosProvider()),
          ChangeNotifierProvider(create: (_) => SessionController()),
        ],
        child: const PharmaSysApp(),
      ),
    );
    expect(find.byType(PharmaSysApp), findsOneWidget);
    expect(find.text('إدارة الصيدلية ونقطة البيع'), findsOneWidget);
    await tester.pumpAndSettle();
  });
}
