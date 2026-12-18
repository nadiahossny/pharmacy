import 'dart:math';
import '../widgets/pharmacy_shortcuts.dart';
import '../widgets/managed_dialog.dart';
import '../widgets/app_layout.dart';
import 'package:flutter/material.dart';
import '../widgets/table_style.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/ledger.dart';
import '../data/pharmafly_preview.dart';
import '../providers/app_provider.dart';
import '../providers/local_reports.dart';
import '../services/report_export.dart';
import '../services/smart_invoice_parser.dart';
import 'reports_screen.dart';
import 'smart_shortages_view.dart';
import 'smart_invoice_importer_screen.dart';
import 'supplier_offers/offers_comparator_screen.dart';

class ShortagesScreen extends StatefulWidget {
  const ShortagesScreen({super.key});
  @override
  State<ShortagesScreen> createState() => _ShortagesScreenState();
}

class _ShortagesScreenState extends State<ShortagesScreen> {
  String query = '', supplier = '';
  bool selectedOnly = false;
  String? error;
  int page = 0;
  final selected = <String>{};
  final horizontal = ScrollController();
  @override
  void dispose() {
    horizontal.dispose();
    super.dispose();
  }

  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  String _fmtDiscount(String v) {
    final d = double.tryParse(v);
    if (d != null && d > 0 && d <= 1) return '${(d * 100).round()}%';
    return v;
  }

  String _fmtNum(String v) {
    if (RegExp(r'^-?(?:0|[1-9]\d*)\.\d{3,}$').hasMatch(v)) {
      final d = double.tryParse(v);
      if (d != null) {
        return d
            .toStringAsFixed(2)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
      }
    }
    return v;
  }

  Future<void> edit({Json? row, bool local = false}) async {
    final name = TextEditingController(text: '${row?['name'] ?? ''}'),
        code = TextEditingController(text: '${row?['code'] ?? ''}'),
        vendor = TextEditingController(text: '${row?['supplier'] ?? ''}'),
        amount = TextEditingController(text: '${row?['requested'] ?? 1}');
    final form = GlobalKey<FormState>();
    final result = await showDialog<Json>(
      context: context,
      builder: (ctx) => ManagedDialog(
        controllers: [name, code, vendor, amount],
        child: AlertDialog(
          title: Text(
            row == null
                ? t('ضيف ناقص يدوي', 'Add a shortage')
                : t('تعديل المطلوب', 'Edit requested quantity'),
          ),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      local
                          ? t(
                              'التعديل ده للمعاينة المحلية بس؛ مش هيترفع للسحابة.',
                              'This edit remains in local preview; it is not uploaded.',
                            )
                          : t(
                              'طلب ناقص مش إضافة مخزون. بيظهر في التطبيق التاني بعد المزامنة.',
                              'A shortage request does not change stock. It appears in the other app after synchronization.',
                            ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('shortage-name'),
                      controller: name,
                      readOnly: row != null,
                      decoration: InputDecoration(
                        labelText: t('اسم الصنف', 'Product name'),
                      ),
                      validator: (v) => (v ?? '').trim().isEmpty
                          ? t('اكتب الاسم', 'Enter a name')
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: code,
                      readOnly: row != null,
                      decoration: InputDecoration(
                        labelText: t('الكود — لو موجود', 'Code — if available'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: vendor,
                      decoration: InputDecoration(
                        labelText: t('المورد', 'Supplier'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('shortage-requested'),
                      controller: amount,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: t(
                          'المطلوب بالعلبة — الكسور مسموحة',
                          'Requested packs — fractions allowed',
                        ),
                      ),
                      validator: (v) {
                        final n = num.tryParse(v ?? '');
                        return n == null || !n.isFinite || n < 0
                            ? t(
                                'اكتب كمية صحيحة، صفر أو أكتر',
                                'Enter zero or a positive quantity',
                              )
                            : null;
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('إلغاء', 'Cancel')),
            ),
            FilledButton(
              key: const ValueKey('save-shortage'),
              onPressed: () {
                if (form.currentState!.validate()) {
                  Navigator.pop(ctx, {
                    'name': name.text.trim(),
                    'code': code.text.trim(),
                    'supplier': vendor.text.trim(),
                    'requested': num.parse(amount.text),
                  });
                }
              },
              child: Text(t('حفظ المطلوب', 'Save request')),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    final repo = context.read<SessionController>().repository!;
    try {
      if (local) {
        await LocalReports.of(repo).editShortage(row!['id'] as String, result);
      } else {
        await repo.saveDraft({
          ...result,
          'id': row?['id'] ?? repo.uuid(),
          'type': 'shortage_request',
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = userErrorText(e));
    }
  }

  String availability(Product? p) {
    if (p == null) return '0';
    final n = p.usable(DateTime.now());
    if (p.pack <= 1) return '$n';
    return _fmtNum('${n / p.pack}');
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Column(
      children: [
        // Phones get short, icon-less tabs so the list keeps the height.
        MediaQuery.sizeOf(context).width < 950
            ? const TabBar(
                tabs: [
                  Tab(text: 'النواقص (تلقائي)'),
                  Tab(text: 'طلبات يدوية / فارمافلاي'),
                ],
              )
            : const TabBar(
                tabs: [
                  Tab(
                    icon: Icon(Icons.assignment_late_outlined),
                    text: 'تقرير النواقص (تلقائي)',
                  ),
                  Tab(
                    icon: Icon(Icons.edit_note),
                    text: 'طلبات النواقص اليدوية / فارمافلاي',
                  ),
                ],
              ),
        Expanded(
          child: TabBarView(
            children: [const SmartShortagesView(), _manualRequests(context)],
          ),
        ),
      ],
    ),
  );

  Widget _manualRequests(BuildContext context) {
    final repo = context.watch<SessionController>().repository!,
        ar = context.watch<AppProvider>().isArabic;
    final store = LocalReports.of(repo);
    return ListenableBuilder(
      listenable: Listenable.merge([repo, store]),
      builder: (context, _) {
        final preview = store.report(LegacyReportKind.shortages);
        final products = {
          for (final p in repo.products) '${p.data['source_id'] ?? p.id}': p,
        };
        final rows = <Json>[
          if (preview != null)
            for (var i = 0; i < preview.rows.length; i++)
              {
                'id': '${preview.id}:row:${preview.sourceRow(i)}',
                'code': PharmaflyPreview.clean(
                  preview.rows[i].elementAtOrNull(1) ?? '',
                ),
                'name': preview.rows[i].elementAtOrNull(2) ?? '',
                'requested':
                    PharmaflyPreview.number(
                      preview.rows[i].elementAtOrNull(3) ?? '',
                    ) ??
                    (preview.rows[i].elementAtOrNull(3) ?? ''),
                'col_t': preview.rows[i].elementAtOrNull(4) ?? '',
                'price': _fmtNum(preview.rows[i].elementAtOrNull(5) ?? ''),
                'col_empty': preview.rows[i].elementAtOrNull(6) ?? '',
                'available': _fmtNum(preview.rows[i].elementAtOrNull(7) ?? ''),
                'average': _fmtNum(preview.rows[i].elementAtOrNull(8) ?? ''),
                'supplier': preview.rows[i].elementAtOrNull(9) ?? '',
                'notes': preview.rows[i].elementAtOrNull(10) ?? '',
                'col_n': preview.rows[i].elementAtOrNull(11) ?? '',
                'last_vendor': preview.rows[i].elementAtOrNull(12) ?? '',
                'last_discount': _fmtDiscount(
                  preview.rows[i].elementAtOrNull(13) ?? '',
                ),
                'local': true,
                ...?store
                    .shortageEdits['${preview.id}:row:${preview.sourceRow(i)}'],
              },
          for (final d in repo.drafts.where(
            (d) => d['type'] == 'shortage_request' && d['fulfilled'] != true,
          ))
            () {
              final prod = products['${d['code']}'];
              final pPrice = prod != null
                  ? _fmtNum('${prod.priceFor(prod.pack) / 100}')
                  : '${d['price'] ?? ''}';
              return {
                ...d,
                'col_t': '${d['col_t'] ?? ''}',
                'price': pPrice,
                'col_empty': '',
                'available': availability(prod),
                'average': '${d['average'] ?? ''}',
                'notes': '${d['notes'] ?? ''}',
                'col_n': '${d['col_n'] ?? ''}',
                'last_vendor':
                    '${d['last_vendor'] ?? prod?.data['last_vendor'] ?? prod?.data['last_supplier'] ?? ''}',
                'last_discount': repo.owner
                    ? '${d['last_discount'] ?? ''}'
                    : '',
                'local': false,
              };
            }(),
        ];
        final vendors =
            rows
                .map((r) => '${r['supplier'] ?? ''}')
                .where((s) => s.isNotEmpty)
                .toSet()
                .toList()
              ..sort();
        if (!vendors.contains(supplier)) supplier = '';
        final tokens = searchText(
          query,
        ).split(' ').where((s) => s.isNotEmpty).toList();
        final filtered = rows
            .where(
              (r) =>
                  tokens.every(
                    searchText(
                      '${r['name']} ${r['code']} ${r['supplier']} ${r['last_vendor'] ?? ''}',
                    ).contains,
                  ) &&
                  (supplier.isEmpty || r['supplier'] == supplier) &&
                  (!selectedOnly || selected.contains(r['id'])),
            )
            .toList();
        final output = selected.isEmpty
            ? filtered
            : rows.where((r) => selected.contains(r['id'])).toList();
        const headers = [
          '',
          'الكود',
          'الاسم',
          'المطلوب',
          'ط',
          'السعر',
          '',
          'الموجود',
          'المتوسط',
          'المورد',
          'ملاحظات',
          'ن',
          'اخر شراء',
          'نسبة خصم اخر شراء',
        ];
        final table = output
            .map(
              (r) => [
                '',
                '${r['code'] ?? ''}',
                '${r['name'] ?? ''}',
                '${r['requested'] ?? ''}',
                '${r['col_t'] ?? ''}',
                '${r['price'] ?? ''}',
                '${r['col_empty'] ?? ''}',
                '${r['available'] ?? ''}',
                '${r['average'] ?? ''}',
                '${r['supplier'] ?? ''}',
                '${r['notes'] ?? ''}',
                '${r['col_n'] ?? ''}',
                '${r['last_vendor'] ?? ''}',
                '${r['last_discount'] ?? ''}',
              ],
            )
            .toList();
        final maxPage = max(0, (filtered.length - 1) ~/ 25);
        if (page > maxPage) page = maxPage;
        final start = min(page * 25, max(0, filtered.length - 1));
        final shown = filtered.skip(page * 25).take(25).toList();
        final colors = Theme.of(context).colorScheme;
        final borderColor = colors.outlineVariant.withValues(alpha: 0.45);
        const flexes = [5, 10, 28, 10, 5, 10, 5, 10, 10, 10, 12, 5, 12, 16, 12];
        return Padding(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
          ),
          child: AppAdaptivePane(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t(
                  'راجع الموجود، وعدّل المطلوب. الطلب لا يغيّر المخزون؛ الاستلام من «إضافة بضاعة».',
                  'Review availability and edit requested packs. Requests do not change stock; receive goods separately.',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('shortages-search'),
                decoration: InputDecoration(
                  labelText: t(
                    'جزء من الاسم، الكود أو المورد',
                    'Part of name, code or supplier',
                  ),
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (s) => setState(() {
                  query = s;
                  page = 0;
                }),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 220,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey(supplier),
                      initialValue: supplier,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: t('المورد', 'Supplier'),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(t('كل الموردين', 'All suppliers')),
                        ),
                        ...vendors.map(
                          (v) => DropdownMenuItem(
                            value: v,
                            child: Text(v, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() {
                        supplier = v ?? '';
                        page = 0;
                      }),
                    ),
                  ),
                  FilledButton.icon(
                    key: const ValueKey('add-shortage'),
                    onPressed: !repo.busy ? () => edit() : null,
                    icon: const Icon(Icons.add),
                    label: Text(t('ضيف ناقص', 'Add shortage')),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('compare-supplier-offers'),
                    onPressed: () => openPharmacyPage(
                      context,
                      const OffersComparatorScreen(),
                      title: t(
                        'مقارنة عروض الموردين',
                        'Compare Supplier Offers',
                      ),
                    ),
                    icon: const Icon(Icons.compare_arrows),
                    label: Text(
                      t('قارن عروض الموردين', 'Compare Supplier Offers'),
                    ),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('open-smart-nawakes-importer'),
                    onPressed: !repo.busy
                        ? () => openPharmacyPage(
                            context,
                            const SmartInvoiceImporterScreen(
                              initialMode: SmartImportMode.nawakes,
                            ),
                            title: t(
                              'الاستيراد الذكي للنواقص والفواتير',
                              'Smart Nawakes & Invoice Importer',
                            ),
                          )
                        : null,
                    icon: const Icon(Icons.document_scanner_outlined),
                    label: Text(
                      t('استيراد ذكي (شيت / صورة)', 'استيراد ذكي (شيت / صورة)'),
                    ),
                  ),
                  if (repo.owner)
                    TextButton(
                      onPressed: () => openPharmacyPage(
                        context,
                        const ReportsScreen(),
                        title: t('معاينة فارمافلاي', 'Pharmafly preview'),
                      ),
                      child: Text(
                        t('افتح تقارير فارمافلاي', 'Open Pharmafly reports'),
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: table.isEmpty
                        ? null
                        : () => ReportExport.save(
                            t('النواقص', 'Shortages'),
                            headers,
                            table,
                          ),
                    icon: const Icon(Icons.download),
                    label: Text(
                      t(
                        'تصدير ${selected.isEmpty ? 'النتائج' : 'المحدد'}',
                        'Export ${selected.isEmpty ? 'results' : 'selection'}',
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: table.isEmpty
                        ? null
                        : () => ReportExport.printRange(
                            context,
                            t('النواقص', 'Shortages'),
                            headers,
                            table,
                            arabic: ar,
                          ),
                    icon: const Icon(Icons.print_outlined),
                    label: Text(t('طباعة', 'Print')),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${filtered.isEmpty ? 0 : start + 1}–${min((page + 1) * 25, filtered.length)} / ${filtered.length} ${t('صنف', 'items')} · ${selected.length} ${t('محدد', 'selected')}',
                  ),
                  IconButton(
                    tooltip: 'السابق',
                    onPressed: page > 0 ? () => setState(() => page--) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  IconButton(
                    tooltip: 'التالي',
                    onPressed: (page + 1) * 25 < filtered.length
                        ? () => setState(() => page++)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                  TextButton(
                    onPressed: () => setState(
                      () => selected.addAll(
                        filtered.map((r) => r['id'] as String),
                      ),
                    ),
                    child: Text(t('تحديد النتائج', 'Select results')),
                  ),
                  TextButton(
                    onPressed: () => setState(() => selected.clear()),
                    child: Text(t('مسح التحديد', 'Clear selection')),
                  ),
                  FilterChip(
                    label: Text(t('المحدد بس', 'Selected only')),
                    selected: selectedOnly,
                    onSelected: (v) => setState(() {
                      selectedOnly = v;
                      page = 0;
                    }),
                  ),
                ],
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 8),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          t(
                            'مفيش نواقص مسجّلة بالبحث ده. ضيف ناقص، أو افتح ملفات فارمافلاي للمعاينة.',
                            'No matching requests. Add a shortage or preview the Pharmafly files.',
                          ),
                        ),
                      )
                    : LayoutBuilder(
                        builder: (context, box) => Scrollbar(
                          controller: horizontal,
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            controller: horizontal,
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: max(box.maxWidth, 1180),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border.all(color: borderColor),
                                ),
                                child: Column(
                                  children: [
                                    Container(
                                      height: 44,
                                      color: TableStyle.of(
                                        context,
                                      ).headerBackground,
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          for (
                                            var c = 0;
                                            c < headers.length;
                                            c++
                                          )
                                            Expanded(
                                              flex: flexes[c],
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  border: BorderDirectional(
                                                    end: BorderSide(
                                                      color: borderColor,
                                                    ),
                                                  ),
                                                ),
                                                child: Padding(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 6,
                                                        vertical: 4,
                                                      ),
                                                  child: Align(
                                                    alignment:
                                                        AlignmentDirectional
                                                            .centerStart,
                                                    child: Text(
                                                      headers[c],
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style:
                                                          TableStyle.of(
                                                            context,
                                                          ).header.copyWith(
                                                            fontSize: 13,
                                                          ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          Expanded(
                                            flex: flexes.last,
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                    vertical: 4,
                                                  ),
                                              child: Align(
                                                alignment: AlignmentDirectional
                                                    .centerStart,
                                                child: Text(
                                                  t('تعديل', 'Edit'),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 12.5,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Expanded(
                                      child: ListView.builder(
                                        itemCount: shown.length,
                                        itemBuilder: (context, i) {
                                          final r = shown[i];
                                          final cells = [
                                            '${r['code'] ?? ''}',
                                            '${r['name'] ?? ''}',
                                            '${r['requested'] ?? ''}',
                                            '${r['col_t'] ?? ''}',
                                            '${r['price'] ?? ''}',
                                            '${r['col_empty'] ?? ''}',
                                            '${r['available'] ?? ''}',
                                            '${r['average'] ?? ''}',
                                            '${r['supplier'] ?? ''}',
                                            '${r['notes'] ?? ''}',
                                            '${r['col_n'] ?? ''}',
                                            '${r['last_vendor'] ?? ''}',
                                            '${r['last_discount'] ?? ''}',
                                          ];
                                          return Card(
                                            margin: EdgeInsets.zero,
                                            elevation: 0,
                                            color: i.isEven
                                                ? colors.surface
                                                : colors.surfaceContainerLow,
                                            shape:
                                                const RoundedRectangleBorder(),
                                            child: Container(
                                              height: 46,
                                              decoration: BoxDecoration(
                                                border: Border(
                                                  bottom: BorderSide(
                                                    color: borderColor,
                                                  ),
                                                ),
                                              ),
                                              child: Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: [
                                                  Expanded(
                                                    flex: flexes[0],
                                                    child: DecoratedBox(
                                                      decoration: BoxDecoration(
                                                        border:
                                                            BorderDirectional(
                                                              end: BorderSide(
                                                                color:
                                                                    borderColor,
                                                              ),
                                                            ),
                                                      ),
                                                      child: Center(
                                                        child: Checkbox(
                                                          value: selected
                                                              .contains(
                                                                r['id'],
                                                              ),
                                                          onChanged: (v) =>
                                                              setState(() {
                                                                if (v == true) {
                                                                  selected.add(
                                                                    r['id']
                                                                        as String,
                                                                  );
                                                                } else {
                                                                  selected
                                                                      .remove(
                                                                        r['id'],
                                                                      );
                                                                }
                                                              }),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  for (
                                                    var c = 0;
                                                    c < cells.length;
                                                    c++
                                                  )
                                                    Expanded(
                                                      flex: flexes[c + 1],
                                                      child: DecoratedBox(
                                                        decoration: BoxDecoration(
                                                          border:
                                                              BorderDirectional(
                                                                end: BorderSide(
                                                                  color:
                                                                      borderColor,
                                                                ),
                                                              ),
                                                        ),
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 6,
                                                                vertical: 4,
                                                              ),
                                                          child: Align(
                                                            alignment:
                                                                AlignmentDirectional
                                                                    .centerStart,
                                                            child: Text(
                                                              cells[c],
                                                              maxLines: 2,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                fontSize: 12.5,
                                                                fontWeight:
                                                                    c == 2
                                                                    ? FontWeight
                                                                          .w700
                                                                    : FontWeight
                                                                          .normal,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  Expanded(
                                                    flex: flexes.last,
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 4,
                                                            vertical: 4,
                                                          ),
                                                      child: OutlinedButton.icon(
                                                        style: OutlinedButton.styleFrom(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 6,
                                                              ),
                                                        ),
                                                        onPressed: !repo.busy
                                                            ? () => edit(
                                                                row: r,
                                                                local:
                                                                    r['local'] ==
                                                                    true,
                                                              )
                                                            : null,
                                                        icon: const Icon(
                                                          Icons.edit_outlined,
                                                          size: 15,
                                                        ),
                                                        label: Text(
                                                          t(
                                                            'عدّل المطلوب',
                                                            'Edit request',
                                                          ),
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 11.5,
                                                              ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
