import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../providers/app_provider.dart';
import '../providers/inventory_provider.dart';
import 'manual_entry_dialog.dart';

class MissingProductState extends StatelessWidget {
  final String query;
  final bool allowSale;
  const MissingProductState({
    super.key,
    required this.query,
    this.allowSale = false,
  });
  @override
  Widget build(BuildContext context) {
    final ar = context.watch<AppProvider>().isArabic;
    final isOwner = Provider.of<SessionController?>(context)?.isOwner ?? true;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.search_off_rounded, size: 40),
              const SizedBox(height: 12),
              Text(
                ar ? 'مفيش صنف مطابق' : 'No matching product',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                isOwner
                    ? (ar
                          ? 'راجع الاسم أو الباركود، أو ضيفه بنفسك.'
                          : 'Check the name or barcode, or add it yourself.')
                    : (ar
                          ? 'راجع الاسم أو الباركود، أو اطلب من المدير يضيف الصنف.'
                          : 'Check the name or barcode, or ask a manager to add it.'),
                textAlign: TextAlign.center,
              ),
              if (isOwner) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const ValueKey('add-missing-product'),
                  icon: const Icon(Icons.add),
                  label: Text(ar ? 'ضيفه بنفسك' : 'Add it yourself'),
                  onPressed: () async {
                    await showManualEntry(
                      context,
                      query: query,
                      allowSale: allowSale,
                    );
                    if (context.mounted) {
                      await context.read<InventoryProvider>().loadMedicines();
                    }
                  },
                ),
                if (allowSale) ...[
                  const SizedBox(height: 8),
                  Text(
                    ar
                        ? 'اختار صنف محفوظ أو بند بيع يدوي في الخطوة الجاية.'
                        : 'Choose a saved product or a manual sale item in the next step.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
