import '../widgets/pharmacy_shortcuts.dart';
import '../widgets/app_layout.dart';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/derived_reports.dart';
import '../data/pharmafly_preview.dart';
import '../data/pharmacy_repository.dart';
import '../providers/app_provider.dart';
import '../providers/local_reports.dart';
import '../services/report_export.dart';
import '../widgets/report_table.dart';
import 'pharmafly_import_screen.dart';
import 'product_movement_screen.dart';

String reportLabel(LegacyReportKind kind, bool ar) => (ar
    ? [
        'الأصناف',
        'المخزون',
        'الصلاحية',
        'النواقص',
        'المبيعات',
        'المشتريات',
        'لم يُبع من ٩٠ يوم',
      ]
    : [
        'Catalog',
        'Stock',
        'Expiry',
        'Shortages',
        'Sales',
        'Purchases',
        'Not sold for 90 days',
      ])[kind.index];

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});
  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  LegacyReportKind kind = LegacyReportKind.stock;
  bool preview = false, review = false, groupExpiryByMonth = false;
  String query = '', supplier = '';
  String issueType = 'all';
  int? sortColumn;
  bool sortAscending = true;
  DateTimeRange? period;
  String? actionError;
  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;
  Future<void> pick(LocalReports store) async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (result.isEmpty) return;
    final files = <String, Uint8List>{};
    for (final f in result) {
      final length = await f.length();
      if (length != null && length > 20 * 1024 * 1024) {
        throw ArgumentError('الملف أكبر من ٢٠ ميجابايت');
      }
      files[f.name] = await f.readAsBytes();
    }
    await store.add(files);
    if (mounted) {
      setState(() {
        preview = true;
        review = false;
      });
    }
  }

  Future<void> action(Future<void> Function() call) async {
    try {
      await call();
    } catch (e) {
      if (mounted) setState(() => actionError = userErrorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<SessionController>().repository!;
    final store = LocalReports.of(repo);
    final ar = context.watch<AppProvider>().isArabic;
    return ListenableBuilder(
      listenable: Listenable.merge([repo, store]),
      builder: (context, _) {
        final report = store.report(kind);
        final issues = store.issues
            .where((i) => issueType == 'all' || i['type'] == issueType)
            .toList();
        final live = _live(repo, store, kind, ar);
        final headers = preview ? (report?.headers.toList() ?? []) : live.$1;
        final source = preview ? (report?.rows ?? []) : live.$2;
        final supplierColumn = headers.indexWhere(
          (h) => [
            'المورد',
            'اسم المورد',
            'اسم المورد الأساسى',
            'المورد الأساسى',
            'Primary Vendor',
          ].contains(h),
        );
        final dateColumn = headers.indexWhere(
          (h) => h == 'التاريخ' || h == 'تاريخ الفاتورة' || h == 'Date',
        );
        final vendors =
            supplierColumn < 0
                  ? <String>[]
                  : source
                        .map((r) => r.elementAtOrNull(supplierColumn) ?? '')
                        .where((s) => s.isNotEmpty)
                        .toSet()
                        .toList()
              ..sort();
        if (!vendors.contains(supplier)) supplier = '';
        final tokens = searchText(
          query,
        ).split(' ').where((s) => s.isNotEmpty).toList();
        final filtered = source.where((r) {
          if (supplier.isNotEmpty &&
              r.elementAtOrNull(supplierColumn) != supplier) {
            return false;
          }
          if (period != null && dateColumn >= 0) {
            final date = DateTime.tryParse(r.elementAtOrNull(dateColumn) ?? '');
            if (date == null ||
                date.isBefore(period!.start) ||
                !date.isBefore(period!.end.add(const Duration(days: 1)))) {
              return false;
            }
          }
          final text = searchText(r.join(' '));
          return tokens.every(text.contains);
        }).toList();
        if (headers.isNotEmpty && sortColumn != null) {
          final column = sortColumn!.clamp(0, headers.length - 1);
          filtered.sort((a, b) {
            final av = a.elementAtOrNull(column) ?? '',
                bv = b.elementAtOrNull(column) ?? '';
            final an = num.tryParse(av), bn = num.tryParse(bv);
            return (sortAscending ? 1 : -1) *
                (an != null && bn != null
                    ? an.compareTo(bn)
                    : av.compareTo(bv));
          });
        }
        final moneyColumn = headers.indexWhere(
          (h) => [
            'المجموع',
            'المجموع المطبوع',
            'صافي جنيه',
            'الصافي ج.م',
            'Sales Value',
            'القيمة',
          ].contains(h),
        );
        final total = moneyColumn < 0
            ? null
            : filtered.fold<num>(
                0,
                (n, r) =>
                    n +
                    (PharmaflyPreview.number(
                          r.elementAtOrNull(moneyColumn) ?? '',
                        ) ??
                        0),
              );
        final missingAmounts = moneyColumn < 0
            ? 0
            : filtered
                  .where(
                    (r) =>
                        PharmaflyPreview.number(
                          r.elementAtOrNull(moneyColumn) ?? '',
                        ) ==
                        null,
                  )
                  .length;
        return Padding(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
          ),
          child: AppAdaptivePane(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (repo.owner)
                    FilledButton.icon(
                      icon: const Icon(Icons.cloud_upload_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const PharmaflyImportScreen(),
                        ),
                      ),
                      label: Text(
                        t(
                          'استيراد فارمافلاي للسحابة',
                          'Import PharmaFly to Cloud',
                        ),
                      ),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('pick-pharmafly-reports'),
                    icon: const Icon(Icons.folder_open),
                    onPressed: store.busy
                        ? null
                        : () => action(() => pick(store)),
                    label: Text(
                      t('معاينة ملفات فارمافلاي', 'Preview Pharmafly files'),
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.swap_vert),
                    label: Text(
                      t('حركة صنف · Ctrl+H', 'Product movement · Ctrl+H'),
                    ),
                    onPressed: () => openPharmacyPage(
                      context,
                      const ProductMovementScreen(),
                      title: t('حركة الصنف', 'Product movement'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, box) => Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: box.maxWidth < 600 ? box.maxWidth : 240,
                      child: DropdownButtonFormField<LegacyReportKind>(
                        initialValue: kind,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: t('التقرير', 'Report'),
                        ),
                        items: [
                          for (final k in LegacyReportKind.values.where(
                            (v) =>
                                repo.owner ||
                                ![
                                  LegacyReportKind.purchases,
                                  LegacyReportKind.inactive,
                                ].contains(v),
                          ))
                            DropdownMenuItem(
                              value: k,
                              child: Text(reportLabel(k, ar)),
                            ),
                        ],
                        onChanged: (k) {
                          if (k != null) {
                            setState(() {
                              kind = k;
                              period = null;
                              supplier = '';
                              sortColumn = null;
                            });
                          }
                        },
                      ),
                    ),
                    SizedBox(
                      width: box.maxWidth < 600 ? box.maxWidth : 240,
                      child: DropdownButtonFormField<bool>(
                        key: ValueKey('source-$preview'),
                        initialValue: preview,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: t('مصدر البيانات', 'Data source'),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: false,
                            child: Text(
                              t(
                                'بيانات الصيدلية (المتزامنة)',
                                'Pharmacy data (synced)',
                              ),
                            ),
                          ),
                          DropdownMenuItem(
                            value: true,
                            child: Text(
                              t(
                                'ملفات فارمافلاي (معاينة بس)',
                                'PharmaFly files (preview only)',
                              ),
                            ),
                          ),
                        ],
                        onChanged: (v) => setState(() {
                          preview = v ?? false;
                          review = false;
                        }),
                      ),
                    ),
                    SizedBox(
                      width: box.maxWidth < 600 ? box.maxWidth : 280,
                      child: TextField(
                        key: const ValueKey('report-search'),
                        decoration: InputDecoration(
                          labelText: t(
                            'بحث بالاسم أو الكود أو المرجع',
                            'Search name, code or reference',
                          ),
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged: (q) => setState(() => query = q),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (preview)
                Text(
                  t(
                    'معاينة محلية: لا تضيف أصناف أو مخزون أو فواتير للسحابة. التاريخ التفصيلي القديم غير متوفر في إجماليات المبيعات والمشتريات.',
                    'Local preview: no products, stock or invoices are posted or uploaded. Invoice summaries do not supply detailed product history.',
                  ),
                ),
              if (kind == LegacyReportKind.inactive)
                Text(
                  preview
                      ? '${t('مرجع ثابت بتاريخ التقرير', 'Static report as of')}: ${report?.asOf.isNotEmpty == true ? report!.asOf : t('غير محدد — حدده قبل المقارنة', 'Unspecified — set it before comparison')}'
                      : t(
                          'أصناف بها رصيد حالى ولم تُبع خلال آخر ٩٠ يوم (محسوبة تلقائياً من السحابة).',
                          'Items in stock with zero sales in the last 90 days (auto-calculated from synced data).',
                        ),
                ),
              if (kind == LegacyReportKind.expiry && !preview) ...[
                const SizedBox(height: 8),
                Wrap(
                  children: [
                    SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: false,
                          label: Text(t('تفصيلي بالتشغيلة', 'By Batch')),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text(
                            t('مجمع بالشهر (YYYY/MM)', 'Grouped YYYY/MM'),
                          ),
                        ),
                      ],
                      selected: {groupExpiryByMonth},
                      onSelectionChanged: (s) =>
                          setState(() => groupExpiryByMonth = s.first),
                    ),
                  ],
                ),
              ],
              if (store.busy) ...[
                const LinearProgressIndicator(),
                Text('${t('جاري قراءة', 'Reading')}: ${store.progress}'),
              ],
              if (store.error != null || actionError != null)
                Text(
                  store.error ?? actionError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${filtered.length} ${t('صف', 'rows')}${total == null ? '' : ' · ${missingAmounts == 0 ? t('إجمالي العمود', 'Column total') : t('إجمالي القيم المعروفة', 'Known-value subtotal')}: ${total.toStringAsFixed(2)} ج.م'}${missingAmounts == 0 ? '' : ' · $missingAmounts ${t('صف من غير قيمة معروفة', 'rows with unknown amounts')}'}',
                  ),
                  if (vendors.isNotEmpty)
                    SizedBox(
                      width: 220,
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('$kind-$preview-$supplier'),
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
                        onChanged: (v) => setState(() => supplier = v ?? ''),
                      ),
                    ),
                  if (dateColumn >= 0)
                    TextButton.icon(
                      icon: const Icon(Icons.date_range),
                      label: Text(
                        period == null
                            ? t('كل التواريخ', 'All dates')
                            : '${period!.start.toString().substring(0, 10)} – ${period!.end.toString().substring(0, 10)}',
                      ),
                      onPressed: () async {
                        final p = await showDateRangePicker(
                          context: context,
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now(),
                        );
                        if (p != null) setState(() => period = p);
                      },
                    ),
                  if (period != null)
                    TextButton(
                      onPressed: () => setState(() => period = null),
                      child: Text(t('مسح الفترة', 'Clear dates')),
                    ),
                  if (preview && report != null)
                    TextButton(
                      onPressed: () async {
                        final d = await showDatePicker(
                          context: context,
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now(),
                          initialDate:
                              DateTime.tryParse(report.asOf) ?? DateTime.now(),
                        );
                        if (d != null) {
                          await store.setAsOf(
                            report,
                            d.toString().substring(0, 10),
                          );
                        }
                      },
                      child: Text(t('تاريخ التقرير', 'Report date')),
                    ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.download),
                    label: Text(t('تصدير النتائج', 'Export results')),
                    onPressed: filtered.isEmpty
                        ? null
                        : () => action(
                            () => ReportExport.save(
                              reportLabel(kind, ar),
                              headers,
                              filtered,
                            ),
                          ),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.print_outlined),
                    label: Text(t('طباعة', 'Print')),
                    onPressed: filtered.isEmpty
                        ? null
                        : () => action(
                            () => ReportExport.printRange(
                              context,
                              reportLabel(kind, ar),
                              headers,
                              filtered,
                              arabic: ar,
                            ),
                          ),
                  ),
                  if (preview)
                    TextButton(
                      onPressed: () => setState(() => review = !review),
                      child: Text(
                        '${t('مراجعة الربط', 'Review mappings')} (${store.issues.length})',
                      ),
                    ),
                ],
              ),
              if (review && preview)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final pair in [
                      ('all', t('كل الملاحظات', 'All issues')),
                      ('quantity', t('فروق الكمية', 'Quantity differences')),
                      ('price', t('أسعار الأجزاء', 'Part prices')),
                      ('date', t('التواريخ', 'Dates')),
                      ('units', t('تقسيم العبوة', 'Pack conversion')),
                      ('expiry', t('الصلاحية', 'Expiry')),
                    ])
                      ChoiceChip(
                        label: Text(
                          '${pair.$2} (${pair.$1 == 'all' ? store.issues.length : store.issues.where((i) => i['type'] == pair.$1).length})',
                        ),
                        selected: issueType == pair.$1,
                        onSelected: (_) => setState(() => issueType = pair.$1),
                      ),
                  ],
                ),
              if (review && preview)
                Expanded(
                  child: ListView.builder(
                    itemCount: issues.length,
                    itemBuilder: (context, i) {
                      final issue = issues[i];
                      return ListTile(
                        leading: const Icon(Icons.fact_check_outlined),
                        title: Text('${issue['code']} · ${issue['name']}'),
                        subtitle: Text('${issue['detail']}'),
                      );
                    },
                  ),
                )
              else
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Text(
                            preview
                                ? t(
                                    'اختار الملفات لعرض المعاينة.',
                                    'Choose files to preview.',
                                  )
                                : t(
                                    'مفيش بيانات متاحة للتقرير ده.',
                                    'No available records for this report.',
                                  ),
                          ),
                        )
                      : ReportTable(
                          key: ValueKey('$kind-$preview'),
                          headers: headers,
                          rows: filtered,
                          onSort: (column, ascending) => setState(() {
                            sortColumn = column;
                            sortAscending = ascending;
                          }),
                          onRow: (i) => showDialog<void>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text(t('تفاصيل الصف', 'Row details')),
                              content: SingleChildScrollView(
                                child: SelectableText(
                                  [
                                    if (preview && report != null)
                                      '${report.name} · ${t('صف المصدر', 'Source row')} ${report.sourceRow(source.indexOf(filtered[i]))}',
                                    for (var c = 0; c < headers.length; c++)
                                      '${arabicHeader(headers[c])}: ${filtered[i].elementAtOrNull(c) ?? ''}',
                                  ].join('\n'),
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx),
                                  child: Text(t('إغلاق', 'Close')),
                                ),
                              ],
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

  (List<String>, List<List<String>>) _live(
    PharmacyRepository repo,
    LocalReports store,
    LegacyReportKind kind,
    bool ar,
  ) {
    final isOwner = repo.owner;
    String cleanNum(num? n, {int maxDecimals = 2}) =>
        DerivedReports.cleanNum(n, maxDecimals: maxDecimals);
    final activeProducts = repo.products.length > 1
        ? repo.products.where((p) => p.id != 'demo-product').toList()
        : repo.products;

    switch (kind) {
      case LegacyReportKind.stock:
        final headers = [
          'ID',
          'Name',
          'Sales Price',
          'Packs',
          'Units',
          'Primary Vendor',
          'Category',
          'Sales Value',
          if (isOwner) ...['Cost Value', 'Average Profit', 'نسبة المكسب'],
          'اخر مورد',
          'المخزن',
        ];
        if (activeProducts.isNotEmpty) {
          return (
            headers,
            [
              for (final p in activeProducts)
                () {
                  final code = p.sourceCode;
                  final salesPrice = p.priceFor(p.pack) / 100;
                  final packs = p.currentPacks;
                  final units = p.currentUnits;
                  final salesVal =
                      (p.data['sales_value'] as num?) ??
                      (salesPrice *
                          (packs + (p.pack > 0 ? units / p.pack : 0)));
                  final costVal =
                      (p.data['cost_value'] as num?) ??
                      ((p.cost / 100) * p.stock);
                  final avgProfit =
                      (p.data['average_profit'] as num?) ??
                      (salesVal - costVal);
                  final profitPct =
                      (p.data['profit_percent'] as num?) ??
                      (salesVal > 0 ? (avgProfit / salesVal) * 100 : 0);
                  return [
                    code,
                    p.name,
                    cleanNum(salesPrice),
                    '$packs',
                    '$units',
                    p.primaryVendor,
                    p.category,
                    cleanNum(salesVal),
                    if (isOwner) ...[
                      cleanNum(costVal),
                      cleanNum(avgProfit),
                      cleanNum(profitPct),
                    ],
                    p.lastSupplier,
                    p.warehouse,
                  ];
                }(),
            ],
          );
        }
        final stockReport = store.report(LegacyReportKind.stock);
        if (stockReport != null && stockReport.rows.isNotEmpty) {
          return (
            headers,
            [
              for (final r in stockReport.rows)
                isOwner
                    ? r
                    : [
                        for (var i = 0; i < r.length; i++)
                          if (![8, 9, 10].contains(i)) r[i],
                      ],
            ],
          );
        }
        return (headers, const []);
      case LegacyReportKind.purchases:
        if (!isOwner) return (const [], const []);
        const headers = [
          'رقم الفاتورة',
          'تاريخ الفاتورة',
          'العملية',
          'اسم المورد',
          'المجموع المطبوع',
          '1% ضريبة',
          'اول ادخال للفاتورة كان بواسطة',
          'اخر تعديل للفاتورة بواسطة',
        ];
        final purchaseReport = store.report(LegacyReportKind.purchases);
        return (
          headers,
          [
            for (final d in repo.documents.where(
              (d) => [
                'purchase',
                'supplier_return',
                'pharmafly_purchase',
              ].contains(d['type']),
            ))
              [
                '${d['invoice_number'] ?? d['reference'] ?? d['id']}',
                '${d['invoice_date'] ?? d['at'] ?? ''}',
                '${d['operation_type'] ?? (d['type'] == 'supplier_return' ? 'مرتجع مشتريات' : 'مشتريات')}',
                '${d['supplier_name'] ?? d['supplier'] ?? d['counterparty'] ?? ''}',
                cleanNum(
                  d['printed_total'] as num? ??
                      (((d['total_minor'] as num? ?? 0) *
                              (d['type'] == 'supplier_return' ? -1 : 1)) /
                          100),
                ),
                cleanNum(
                  d['tax_1_pct'] as num? ??
                      ((d['tax_minor'] as num? ?? 0) / 100),
                  maxDecimals: 3,
                ),
                '${d['created_by'] ?? ''}',
                '${d['last_modified_by'] ?? d['updated_by'] ?? ''}',
              ],
            ...?purchaseReport?.rows,
          ],
        );
      case LegacyReportKind.catalog:
        final headers = [
          'كود',
          'اسم الصنف',
          'سعر البيع',
          'اسم المورد',
          if (isOwner) ...['نسبة الخصم', 'خصم اضافى'],
          'الضريبة',
          'تصنيف الصنف',
          'عدد الاجزاء',
          'الرصيد الحالى',
          if (isOwner) ...['متوسط التكلفة', '%متوسط التكلفة'],
          'الباركود الدولى',
        ];
        if (activeProducts.isNotEmpty) {
          return (
            headers,
            activeProducts
                .map(
                  (p) => [
                    p.sourceCode,
                    p.name,
                    cleanNum(p.priceFor(p.pack) / 100),
                    p.primaryVendor,
                    if (isOwner) ...[
                      cleanNum(p.discountPct, maxDecimals: 3),
                      cleanNum(p.extraDiscount, maxDecimals: 3),
                    ],
                    cleanNum(p.taxPct, maxDecimals: 3),
                    p.category,
                    '${p.pack}',
                    '${p.currentPacks}:${p.currentUnits}',
                    if (isOwner) ...[
                      cleanNum(p.avgCost),
                      cleanNum(p.avgCostPct),
                    ],
                    p.barcode,
                  ],
                )
                .toList(),
          );
        }
        final catalogReport = store.report(LegacyReportKind.catalog);
        if (catalogReport != null && catalogReport.rows.isNotEmpty && isOwner) {
          return (headers, catalogReport.rows);
        }
        return (headers, const []);
      case LegacyReportKind.expiry:
        if (groupExpiryByMonth) {
          return DerivedReports.expiryGrouped(repo, isOwner: isOwner);
        }
        if (activeProducts.isNotEmpty) {
          return DerivedReports.expiryDetail(repo);
        }
        final expiryReport = store.report(LegacyReportKind.expiry);
        if (expiryReport != null && expiryReport.rows.isNotEmpty) {
          return (expiryReport.headers, expiryReport.rows);
        }
        return DerivedReports.expiryDetail(repo);
      case LegacyReportKind.sales:
        const headers = [
          'كود البيع',
          'مبيعات؟',
          'نوعية البيع',
          'كود العميل',
          'اسم العميل',
          'المنتسب 1',
          'المنتسب 2',
          'التاريخ',
          'الوقت',
          'الوقت بالدقائق لانهاء العملية',
          'المجموع',
          'الخصم',
          'المدفوع',
          'الباقى',
          'بواسطة',
          'مندوب توصيل الطلبات',
          'المستخدم',
          'اسم البائع',
          'المخزن',
        ];
        final salesReport = store.report(LegacyReportKind.sales);
        return (
          headers,
          [
            for (final d in repo.documents.where(
              (d) => [
                'sale',
                'customer_return',
                'pharmafly_sale',
              ].contains(d['type']),
            ))
              [
                '${d['sale_id'] ?? d['reference'] ?? d['id']}',
                '${d['transaction_type'] ?? (d['type'] == 'customer_return' ? 'مرتجع مبيعات' : 'مبيعات')}',
                '${d['payment_type'] ?? d['payment_method'] ?? d['method'] ?? 'نقدى'}',
                '${d['customer_id'] ?? d['customer_code'] ?? d['party_id'] ?? '0'}',
                '${d['customer_name'] ?? 'نقدى'}',
                '${d['profit_1'] ?? ''}',
                '${d['profit_2'] ?? ''}',
                '${d['sale_date'] ?? d['at'] ?? ''}',
                '${d['sale_time'] ?? ''}',
                '${d['duration_mins'] ?? 0}',
                cleanNum(
                  d['total'] as num? ??
                      (((d['total_minor'] as num? ?? 0) *
                              (d['type'] == 'customer_return' ? -1 : 1)) /
                          100),
                ),
                cleanNum(
                  d['discount'] as num? ??
                      ((d['discount_minor'] as num? ?? 0) / 100),
                ),
                cleanNum(
                  d['paid'] as num? ??
                      ((d['paid_minor'] ?? d['total_minor'] as num? ?? 0) /
                          100),
                ),
                cleanNum(
                  d['remaining'] as num? ??
                      ((d['remaining_minor'] as num? ?? 0) / 100),
                ),
                '${d['source'] ?? d['created_by'] ?? 'POS'}',
                '${d['delivery_rep'] ?? ''}',
                '${d['user_role'] ?? d['created_by'] ?? ''}',
                '${d['seller_name'] ?? d['seller'] ?? ''}',
                '${d['warehouse'] ?? 'Main'}',
              ],
            ...?salesReport?.rows,
          ],
        );
      case LegacyReportKind.shortages:
        final liveShortages = DerivedReports.shortages(repo, isOwner: isOwner);
        if (liveShortages.$2.isNotEmpty || activeProducts.isNotEmpty) {
          return liveShortages;
        }
        final shortageReport = store.report(LegacyReportKind.shortages);
        if (shortageReport != null && shortageReport.rows.isNotEmpty) {
          return (shortageReport.headers.toList(), shortageReport.rows);
        }
        return liveShortages;
      case LegacyReportKind.inactive:
        if (!isOwner) return (const [], const []);
        final liveStagnant = DerivedReports.stagnant90Days(repo);
        if (liveStagnant.$2.isNotEmpty || activeProducts.isNotEmpty) {
          return liveStagnant;
        }
        final inactiveReport = store.report(LegacyReportKind.inactive);
        return (liveStagnant.$1, inactiveReport?.rows ?? const []);
    }
  }
}
