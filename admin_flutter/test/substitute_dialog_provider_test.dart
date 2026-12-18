import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:admin_flutter/models/medicine_model.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/widgets/substitute_dialog.dart';

void main() {
  testWidgets(
    'SubstituteDialog opens when InventoryProvider lives below MaterialApp (SessionGate layout)',
    (tester) async {
      final inventory = InventoryProvider();
      final medicine = MedicineModel(
        id: 'm1',
        name: 'AUGMENTIN 1G',
        genericName: 'amoxicillin',
        price: 100,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ChangeNotifierProvider.value(
            value: inventory,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => SubstituteDialog.show(context, medicine),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SubstituteDialog), findsOneWidget);
    },
  );
}
