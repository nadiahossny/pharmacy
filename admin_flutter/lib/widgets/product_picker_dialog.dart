import 'package:flutter/material.dart';
import '../data/ledger.dart';

/// Shown when one scanned barcode belongs to several items. Arrow keys move,
/// Enter picks, Esc cancels.
Future<Product?> showBarcodeProductPicker(
  BuildContext context,
  List<Product> products, {
  required String barcode,
  bool arabic = true,
}) {
  String t(String ar, String en) => arabic ? ar : en;
  return showDialog<Product>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(
        t(
          'الباركود $barcode متسجل على أكتر من صنف — اختار الصنف',
          'Barcode $barcode matches several items — pick one',
        ),
      ),
      content: SizedBox(
        width: 560,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (var i = 0; i < products.length; i++)
              _PickerTile(
                key: ValueKey('barcode-pick-${products[i].id}'),
                product: products[i],
                autofocus: i == 0,
                t: t,
                onPick: () => Navigator.pop(ctx, products[i]),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(t('إلغاء (Esc)', 'Cancel (Esc)')),
        ),
      ],
    ),
  );
}

class _PickerTile extends StatelessWidget {
  final Product product;
  final bool autofocus;
  final String Function(String, String) t;
  final VoidCallback onPick;
  const _PickerTile({
    super.key,
    required this.product,
    required this.autofocus,
    required this.t,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final p = product;
    final details = [
      '${p.data['strength'] ?? ''}'.trim(),
      p.primaryVendor.trim(),
    ].where((e) => e.isNotEmpty).join(' • ');
    final packPrice = (p.priceFor(p.pack) / 100).toStringAsFixed(2);
    return ListTile(
      autofocus: autofocus,
      leading: const Icon(Icons.medication_outlined),
      title: Text(p.name),
      subtitle: Text(
        [
          if (details.isNotEmpty) details,
          '${t('العبوة', 'Pack')}: ${p.pack}',
          '${t('سعر الجمهور', 'Public')}: $packPrice',
          '${t('الرصيد', 'Stock')}: ${p.currentPacks}${p.currentUnits > 0 ? ' + ${p.currentUnits}' : ''}',
        ].join('   |   '),
      ),
      onTap: onPick,
    );
  }
}
