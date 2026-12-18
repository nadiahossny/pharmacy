import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/import_service.dart';
import '../data/ledger.dart';
import '../providers/app_provider.dart';
import '../services/smart_invoice_parser.dart';
import '../widgets/app_layout.dart';
import '../widgets/manual_entry_dialog.dart';
import '../widgets/pharmacy_shortcuts.dart';
import '../widgets/product_picker_dialog.dart';
import 'smart_invoice_importer_screen.dart';

class StockIntakeScreen extends StatefulWidget {
  const StockIntakeScreen({super.key});
  @override
  State<StockIntakeScreen> createState() => _StockIntakeScreenState();
}

class _StockIntakeScreenState extends State<StockIntakeScreen> {
  final form = GlobalKey<FormState>();
  final search = TextEditingController(),
      quantity = TextEditingController(),
      expiry = TextEditingController();
  final batch = TextEditingController(), cost = TextEditingController();
  Product? selected;
  int unit = 1;
  String? receiptId, error, saved;
  bool busy = false;
  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;
  @override
  void dispose() {
    for (final c in [search, quantity, expiry, batch, cost]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (selected == null || !form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
      saved = null;
    });
    try {
      final repo = context.read<SessionController>().repository!;
      receiptId ??= repo.uuid();
      await repo.receiveStock(
        id: receiptId!,
        productId: selected!.id,
        quantity: int.parse(_latin(quantity.text)),
        unitSize: unit,
        expiry: expiry.text.trim(),
        batchNumber: batch.text,
        unitCost: cost.text.trim().isEmpty
            ? null
            : piastres(num.parse(_latin(cost.text))),
      );
      if (mounted) {
        setState(() {
          saved = t(
            'اتحفظت الإضافة، والمخزون اتحدّث. راجع حالة المزامنة فوق.',
            'Receipt saved and stock updated. Check synchronization status above.',
          );
          receiptId = null;
          selected = null;
          search.clear();
          quantity.clear();
          expiry.clear();
          batch.clear();
          cost.clear();
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = userErrorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Scanner Enter: one barcode hit is picked at once; several items sharing
  /// the barcode open a picker instead of silently taking the first.
  Future<void> pickByBarcode(String query) async {
    final repo = context.read<SessionController>().repository!;
    final hits = activeBarcodeMatches(repo.products, query);
    Product? chosen;
    if (hits.length == 1) {
      chosen = hits.single;
    } else if (hits.length > 1) {
      chosen = await showBarcodeProductPicker(
        context,
        hits,
        barcode: query.trim(),
        arabic: context.read<AppProvider>().isArabic,
      );
    }
    if (chosen == null || !mounted) return;
    setState(() {
      selected = chosen;
      unit = chosen!.pack;
      error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<SessionController>().repository!;
    final matches = repo.products
        .where((p) => p.matches(search.text))
        .take(8)
        .toList();
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) => SingleChildScrollView(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: AppFormSection(
              title: t('إضافة بضاعة', 'Receive stock'),
              icon: Icons.add_box_outlined,
              description: t(
                'سجّل اللي دخل الصيدلية بكمية وصلاحية واضحة. الإضافة دي للمخزون؛ مش فاتورة شراء أو سداد مورد.',
                'Record incoming goods with a quantity and expiry. This adds stock; it is not a purchase invoice or supplier payment.',
              ),
              child: Form(
                key: form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton.tonalIcon(
                        key: const ValueKey('open-smart-vendor-importer'),
                        onPressed: busy
                            ? null
                            : () => openPharmacyPage(
                                context,
                                const SmartInvoiceImporterScreen(
                                  initialMode: SmartImportMode.vendorInvoice,
                                ),
                                title: t(
                                  'الاستيراد الذكي لفواتير الشركات والمخازن',
                                  'Smart Vendor Invoice Importer',
                                ),
                              ),
                        icon: const Icon(Icons.document_scanner_rounded),
                        label: Text(
                          t(
                            'استيراد فاتورة مورد أو شيت مخزن (Excel / صورة)',
                            'استيراد فاتورة مورد ذكي (إكسل / صورة)',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (selected == null) ...[
                      TextField(
                        controller: search,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (q) => pickByBarcode(q),
                        decoration: InputDecoration(
                          labelText: t(
                            'دوّر بالاسم أو الباركود',
                            'Search by name or barcode',
                          ),
                          prefixIcon: const Icon(Icons.search),
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final p in matches)
                        ListTile(
                          title: Text(p.name),
                          subtitle: Text(
                            '${p.data['barcode'] ?? ''} • ${p.pack} ${t('وحدة في العلبة', 'units per pack')}',
                          ),
                          trailing: const Icon(Icons.add_circle_outline),
                          onTap: () => setState(() {
                            selected = p;
                            unit = p.pack;
                            error = null;
                          }),
                        ),
                      if (matches.isEmpty)
                        Text(
                          t(
                            'مفيش صنف مطابق. ضيف بياناته الأول.',
                            'No matching product. Add its details first.',
                          ),
                        ),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.add),
                        label: Text(t('إضافة صنف جديد', 'Add new product')),
                        onPressed: busy
                            ? null
                            : () async {
                                final result = await showManualEntry(
                                  context,
                                  query: search.text,
                                );
                                if (result != null && mounted) {
                                  setState(() {
                                    selected = repo.products.firstWhere(
                                      (p) => p.id == result.id,
                                    );
                                    unit = selected!.pack;
                                  });
                                }
                              },
                      ),
                    ] else ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(selected!.name),
                        trailing: IconButton(
                          tooltip: t('تغيير الصنف', 'Change product'),
                          icon: const Icon(Icons.close),
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                  selected = null;
                                  receiptId = null;
                                }),
                        ),
                      ),
                      const SizedBox(height: 12),
                      AppFieldPair(
                        first: TextFormField(
                          key: const ValueKey('stock-receipt-quantity'),
                          controller: quantity,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: t(
                              'الكمية اللي وصلت',
                              'Quantity received',
                            ),
                          ),
                          validator: (v) => (int.tryParse(_latin(v ?? '')) ?? 0) > 0
                              ? null
                              : t(
                                  'اكتب عدد صحيح أكبر من صفر',
                                  'Enter a positive whole number',
                                ),
                        ),
                        second: DropdownButtonFormField<int>(
                          key: ValueKey(selected!.id),
                          initialValue: unit,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: t('وحدة الكمية', 'Quantity unit'),
                          ),
                          items: [
                            for (final size in {
                              1,
                              selected!.pack,
                              if (selected!.data['strip_units'] != null)
                                selected!.data['strip_units'] as int,
                            })
                              DropdownMenuItem(
                                value: size,
                                child: Text(
                                  size == 1
                                      ? t('وحدة واحدة', 'Base unit')
                                      : '$size ${t('وحدات', 'base units')}',
                                ),
                              ),
                          ],
                          onChanged: busy
                              ? null
                              : (v) => setState(() {
                                  unit = v ?? 1;
                                }),
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        key: const ValueKey('stock-receipt-expiry'),
                        controller: expiry,
                        textDirection: TextDirection.ltr,
                        decoration: InputDecoration(
                          labelText: t('تاريخ الصلاحية', 'Expiry date'),
                          helperText: 'YYYY-MM-DD',
                          suffixIcon: IconButton(
                            tooltip: t('اختار التاريخ', 'Choose date'),
                            icon: const Icon(Icons.calendar_month),
                            onPressed: busy
                                ? null
                                : () async {
                                    final now = DateTime.now();
                                    final date = await showDatePicker(
                                      context: context,
                                      initialDate: now,
                                      firstDate: DateTime(
                                        now.year,
                                        now.month,
                                        now.day,
                                      ),
                                      lastDate: DateTime(now.year + 20),
                                    );
                                    if (date != null) {
                                      expiry.text = date
                                          .toIso8601String()
                                          .substring(0, 10);
                                    }
                                  },
                          ),
                        ),
                        validator: (v) {
                          try {
                            final value = ImportService.date(v?.trim() ?? '');
                            return value != null &&
                                    value.compareTo(
                                          DateTime.now()
                                              .toIso8601String()
                                              .substring(0, 10),
                                        ) >=
                                        0
                                ? null
                                : t(
                                    'اختار صلاحية سارية',
                                    'Choose a current expiry date',
                                  );
                          } catch (_) {
                            return t(
                              'اكتب التاريخ بالشكل الموضّح',
                              'Use the displayed date format',
                            );
                          }
                        },
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: batch,
                        decoration: InputDecoration(
                          labelText: t(
                            'رقم التشغيلة — اختياري',
                            'Batch number — optional',
                          ),
                          helperText: t(
                            'لو فاضي، هيتحفظ مرجع داخلي للإضافة.',
                            'If blank, an internal receipt reference is saved.',
                          ),
                          helperMaxLines: 2,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: cost,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: t(
                            'تكلفة وحدة الكمية المختارة — اختياري',
                            'Cost per selected quantity unit — optional',
                          ),
                          helperText: t(
                            'سيبها فاضية لو مش معروفة.',
                            'Leave blank if unknown.',
                          ),
                        ),
                        validator: (v) {
                          if ((v ?? '').trim().isEmpty) return null;
                          try {
                            piastres(num.parse(_latin(v!)));
                            return null;
                          } catch (_) {
                            return t('راجع التكلفة', 'Check cost');
                          }
                        },
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        key: const ValueKey('save-stock-receipt'),
                        icon: const Icon(Icons.check),
                        onPressed: busy || !repo.counter || !repo.owner
                            ? null
                            : save,
                        label: Text(
                          t('تأكيد إضافة البضاعة', 'Confirm stock receipt'),
                        ),
                      ),
                    ],
                    if (!repo.counter)
                      Text(
                        t(
                          'إضافة الكمية من جهاز متفعّل ككاشير. تقدر تراجع الأصناف هنا، أو تفعّل الجهاز ده من الإعدادات ← أجهزة الكاشير.',
                          'Receive quantities on a counter device. You can review products here, or activate this device in Settings → Counter devices.',
                        ),
                      ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (saved != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Text(saved!),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// «١٢» → «12», «٢٫٥» → «2.5»: the counter keyboard may type Arabic digits.
String _latin(String raw) => raw
    .replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x660}')
    .replaceAll('٫', '.')
    .trim();
