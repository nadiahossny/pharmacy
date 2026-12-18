import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/ledger.dart';
import '../models/medicine_model.dart';
import '../providers/app_provider.dart';
import '../providers/pos_provider.dart';

/// A missing result can become a catalog entry or an explicitly untracked sale.
Future<MedicineModel?> showManualEntry(
  BuildContext context, {
  String query = '',
  bool allowSale = false,
}) {
  final pos = allowSale ? context.read<PosProvider>() : null;
  return showDialog<MedicineModel>(
    context: context,
    builder: (_) => pos == null
        ? _ManualEntryDialog(query: query, allowSale: false)
        : ChangeNotifierProvider.value(
            value: pos,
            child: _ManualEntryDialog(query: query, allowSale: true),
          ),
  );
}

class _ManualEntryDialog extends StatefulWidget {
  final String query;
  final bool allowSale;
  const _ManualEntryDialog({required this.query, required this.allowSale});
  @override
  State<_ManualEntryDialog> createState() => _ManualEntryDialogState();
}

class _ManualEntryDialogState extends State<_ManualEntryDialog> {
  final form = GlobalKey<FormState>();
  late final TextEditingController name, barcode;
  final price = TextEditingController(),
      pack = TextEditingController(text: '1'),
      quantity = TextEditingController(text: '1');
  final reason = TextEditingController(text: 'الصنف مش مسجّل');
  bool manual = false, saving = false;
  String? error;
  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;
  @override
  void initState() {
    super.initState();
    final isCode = RegExp(r'^\d{6,}$').hasMatch(widget.query.trim());
    name = TextEditingController(text: isCode ? '' : widget.query.trim());
    barcode = TextEditingController(text: isCode ? widget.query.trim() : '');
  }

  @override
  void dispose() {
    for (final c in [name, barcode, price, pack, quantity, reason]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final repo = context.read<SessionController>().repository!;
      if (!repo.owner) {
        throw StateError(
          t(
            'استخدم حساب الصيدلية لإضافة صنف.',
            'Use the pharmacy account to add an item.',
          ),
        );
      }
      final amount = piastres(num.parse(price.text.trim()));
      if (manual) {
        context.read<PosProvider>().addManualItem(
          name: name.text,
          price: amount / 100,
          quantity: int.parse(quantity.text),
          reason: reason.text,
        );
        if (mounted) Navigator.pop(context);
        return;
      }
      final code = barcode.text.trim();
      final shared =
          code.isNotEmpty &&
          repo.products.any((p) => p.data['barcode'] == code);
      final id = repo.uuid();
      await repo.saveProduct({
        'id': id,
        'name': name.text.trim(),
        'name_ar': name.text.trim(),
        'barcode': code,
        'pack_units': int.parse(pack.text),
        'price_minor': amount,
        'min_stock_alert': 5,
      });
      if (mounted) {
        if (shared) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              content: Text(
                t(
                  'ملحوظة: الباركود ده متسجل على صنف تاني كمان. عند السكان هتختار الصنف من قائمة.',
                  'Note: another item shares this barcode. Scanning will ask which item.',
                ),
              ),
            ),
          );
        }
        Navigator.pop(
          context,
          MedicineModel(
            id: id,
            name: name.text.trim(),
            genericName: '',
            price: amount / 100,
          ),
        );
      }
    } catch (e) {
      if (mounted) setState(() => error = userErrorText(e));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('ضيفه بنفسك', 'Add it yourself')),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.allowSale)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t('بند بيع يدوي', 'Manual sale item')),
                  value: manual,
                  onChanged: saving
                      ? null
                      : (value) => setState(() => manual = value),
                ),
              Text(
                manual
                    ? t(
                        'بيتضاف للفاتورة بس. مش بيتخصم من المخزون ومش له متابعة صلاحية أو تكلفة.',
                        'Adds to this invoice only. No stock deduction, expiry tracking or known cost.',
                      )
                    : t(
                        'صنف محفوظ من غير كمية. ضيف بضاعته وصلاحيتها قبل ما تبيعه.',
                        'Creates a catalog item without stock. Receive its goods and expiry before selling.',
                      ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('manual-name'),
                controller: name,
                decoration: InputDecoration(
                  labelText: t('اسم الصنف', 'Item name'),
                ),
                validator: (v) => (v ?? '').trim().isEmpty
                    ? t('اكتب الاسم', 'Enter a name')
                    : null,
              ),
              const SizedBox(height: 12),
              if (!manual) ...[
                TextFormField(
                  controller: barcode,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: t('الباركود', 'Barcode'),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: pack,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: t(
                      'عدد الوحدات في العلبة',
                      'Base units per pack',
                    ),
                  ),
                  validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0
                      ? t(
                          'اكتب عدد صحيح أكبر من صفر',
                          'Enter a positive whole number',
                        )
                      : null,
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                key: const ValueKey('manual-price'),
                controller: price,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: t('سعر الوحدة بالجنيه', 'Unit price in EGP'),
                ),
                validator: (v) {
                  try {
                    return piastres(num.parse(v ?? '')) > 0
                        ? null
                        : t('اكتب سعر أكبر من صفر', 'Enter a positive price');
                  } catch (_) {
                    return t(
                      'اكتب سعر صحيح، بحد أقصى رقمين بعد العلامة',
                      'Enter a price with at most two decimal places',
                    );
                  }
                },
              ),
              if (manual) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: quantity,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: t('الكمية', 'Quantity'),
                  ),
                  validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0
                      ? t('راجع الكمية', 'Check quantity')
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: reason,
                  decoration: InputDecoration(
                    labelText: t(
                      'سبب الإدخال اليدوي',
                      'Reason for manual entry',
                    ),
                  ),
                  validator: (v) => (v ?? '').trim().isEmpty
                      ? t('اكتب السبب', 'Enter a reason')
                      : null,
                ),
              ],
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => Navigator.pop(context),
        child: Text(t('إلغاء', 'Cancel')),
      ),
      FilledButton(
        key: const ValueKey('save-manual-entry'),
        onPressed: saving ? null : save,
        child: Text(
          manual
              ? t('تأكيد وإضافة للفاتورة', 'Confirm and add to invoice')
              : t('حفظ الصنف', 'Save product'),
        ),
      ),
    ],
  );
}
