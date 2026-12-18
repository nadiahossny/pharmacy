import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../data/pharmacy_rules.dart';
import '../models/medicine_model.dart';
import '../providers/inventory_provider.dart';
import 'status_pill.dart';

/// Shown when the cashier picks an item that cannot be sold as-is:
///  * zero recorded stock -> warning + 1-click "بيع على أي حال (تحديث الرصيد)"
///  * confirmed expired   -> hard block, but alternatives are still offered
/// Also used to browse alternatives (البدائل المتاحة) for any item.
class SubstituteDialog extends StatelessWidget {
  final MedicineModel medicine;
  final ValueChanged<MedicineModel>? onSelectSubstitute;

  /// When set and the item is not hard-blocked (expired/inactive), the dialog
  /// offers the "sell anyway" override.
  final VoidCallback? onSellAnyway;
  final int? availableUnits;
  final int? requestedUnits;

  const SubstituteDialog({
    super.key,
    required this.medicine,
    this.onSelectSubstitute,
    this.onSellAnyway,
    this.availableUnits,
    this.requestedUnits,
  });

  static Future<void> show(
    BuildContext context,
    MedicineModel medicine, {
    ValueChanged<MedicineModel>? onSelectSubstitute,
    VoidCallback? onSellAnyway,
    int? availableUnits,
    int? requestedUnits,
  }) {
    // The dialog opens on the root navigator, above the per-session
    // MultiProvider in SessionGate, so hand the caller's provider over.
    final inventory = context.read<InventoryProvider>();
    return showDialog(
      context: context,
      builder: (ctx) => ChangeNotifierProvider<InventoryProvider>.value(
        value: inventory,
        child: SubstituteDialog(
          medicine: medicine,
          onSelectSubstitute: onSelectSubstitute,
          onSellAnyway: onSellAnyway,
          availableUnits: availableUnits,
          requestedUnits: requestedUnits,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inventory = context.watch<InventoryProvider>();
    final substitutes = inventory.findSubstitutes(medicine);
    final status = medicine.saleStatus;
    final theme = Theme.of(context);
    final canOverride = onSellAnyway != null && !status.hardBlocked;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFFCBD5E1), width: 1.5),
        ),
        child: Container(
          width: 680,
          constraints: const BoxConstraints(maxHeight: 640),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      medicine.name,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  StatusPill.forSale(status),
                ],
              ),
              if (medicine.genericName.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('المادة الفعالة: ${medicine.genericName}'),
                ),
              const SizedBox(height: 12),
              if (status == SaleStatus.zeroStock)
                _Banner(
                  tone: PillTone.warn,
                  text:
                      'الرصيد مسجل صفر بالمخزن. لو العلبة موجودة فعلاً على الرف، '
                      'اضغط "بيع على أي حال" وهيتسجل البيع ويتعلّم الصنف للمراجعة وتحديث الرصيد.',
                )
              else if (canOverride)
                _Banner(
                  tone: PillTone.warn,
                  text:
                      'الرصيد المسجل (${availableUnits ?? medicine.stockQuantity} وحدة)'
                      '${requestedUnits != null ? ' أقل من الكمية المطلوبة ($requestedUnits وحدة)' : ' مش كفاية'}. '
                      'لو الكمية موجودة فعلاً على الرف، اضغط "بيع على أي حال" وهيتسجل البيع ويتعلّم الصنف للمراجعة وتحديث الرصيد.',
                ),
              if (status == SaleStatus.expiredOnly)
                _Banner(
                  tone: PillTone.bad,
                  text:
                      'الكمية المسجلة منتهية الصلاحية (${medicine.expiredQuantity} وحدة) '
                      'وممنوع بيعها. اختار بديل من القائمة.',
                ),
              if (canOverride) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const ValueKey('sell-anyway'),
                  style: FilledButton.styleFrom(
                    backgroundColor: PillColors.warnText,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                    textStyle: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    onSellAnyway!();
                  },
                  icon: const Icon(Icons.point_of_sale),
                  label: const Text('بيع على أي حال (تحديث الرصيد)'),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                'البدائل المتاحة (${substitutes.length})',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Text(
                'أصناف ليها نفس المادة الفعالة، أو بدائل اعتمدها الصيدلي. المتاح للبيع يظهر الأول.',
              ),
              const SizedBox(height: 8),
              Flexible(
                child: substitutes.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'مفيش بدائل مسجلة. سجّل المادة الفعالة للصنف من شاشة المخزون عشان البدائل تظهر تلقائياً.',
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: substitutes.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, i) {
                          final s = substitutes[i];
                          final sellable = !s.saleStatus.hardBlocked;
                          return Material(
                            color: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                              side: const BorderSide(
                                color: Color(0xFFCBD5E1),
                                width: 1.5,
                              ),
                            ),
                            child: ListTile(
                              title: Text(
                                s.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                '${s.genericName} · الرصيد المتاح: ${s.stockLabel} · سعر الجمهور: ${s.price.toStringAsFixed(2)} ج',
                              ),
                              leading: StatusPill.forSale(s.saleStatus),
                              trailing: onSelectSubstitute == null || !sellable
                                  ? null
                                  : FilledButton(
                                      onPressed: () {
                                        Navigator.pop(context);
                                        onSelectSubstitute!(s);
                                      },
                                      child: const Text('اختيار'),
                                    ),
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('إغلاق'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final PillTone tone;
  final String text;
  const _Banner({required this.tone, required this.text});
  @override
  Widget build(BuildContext context) {
    final (fill, ink, border) = tone == PillTone.bad
        ? (PillColors.badFill, PillColors.badText, PillColors.badBorder)
        : (
            PillColors.warnFill,
            PillColors.warnText,
            PillColors.warnBorder,
          );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border, width: 1.5),
      ),
      child: Text(
        text,
        style: TextStyle(color: ink, fontWeight: FontWeight.w700, fontSize: 15),
      ),
    );
  }
}
