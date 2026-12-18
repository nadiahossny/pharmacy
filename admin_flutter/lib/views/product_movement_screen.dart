import '../widgets/app_layout.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/document_labels.dart';
import '../data/ledger.dart';
import '../data/pharmacy_repository.dart';
import '../data/product_movement.dart';
import '../providers/app_provider.dart';
import '../services/report_export.dart';
import '../widgets/report_table.dart';

class ProductMovementScreen extends StatefulWidget {
  final String? productId;
  const ProductMovementScreen({super.key, this.productId});
  @override
  State<ProductMovementScreen> createState() => _ProductMovementScreenState();
}

class _ProductMovementScreenState extends State<ProductMovementScreen> {
  final _searchCtrl = TextEditingController();
  String query = '';
  String? productId;
  DateTimeRange? period;

  List<Product>? _searchSource;
  CatalogSearch _catalogSearch = CatalogSearch(const []);
  String? _cachedProdId;
  List<Json>? _cachedDocs;
  int _cachedDocsLen = -1;
  DateTimeRange? _cachedPeriod;
  List<Json> _cachedEvents = const [];

  @override
  void initState() {
    super.initState();
    productId = widget.productId;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  CatalogSearch _searchIndex(PharmacyRepository repo) {
    if (!identical(_searchSource, repo.products)) {
      _searchSource = repo.products;
      _catalogSearch = CatalogSearch(repo.products.map((p) => p.data));
    }
    return _catalogSearch;
  }

  List<Json> _eventsFor(Product selected, PharmacyRepository repo) {
    if (_cachedProdId == selected.id &&
        identical(_cachedDocs, repo.documents) &&
        _cachedDocsLen == repo.documents.length &&
        _cachedPeriod == period) {
      return _cachedEvents;
    }
    _cachedProdId = selected.id;
    _cachedDocs = repo.documents;
    _cachedDocsLen = repo.documents.length;
    _cachedPeriod = period;
    return _cachedEvents = ProductMovement.rows(
      selected,
      repo.documents,
      from: period?.start,
      until: period?.end.add(const Duration(days: 1)),
    );
  }

  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<SessionController>().repository!;
    final ar = context.watch<AppProvider>().isArabic;
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) {
        final selected = productId == null
            ? null
            : repo.productIndex[productId!];
        final matchIds = _searchIndex(repo).search(query, limit: 30);
        final matchedProducts = [
          for (final id in matchIds)
            if (repo.productIndex[id] != null) repo.productIndex[id]!,
        ];
        final events = selected == null
            ? const <Json>[]
            : _eventsFor(selected, repo);
        final headers = [
          t('التاريخ', 'Date'),
          t('الحركة', 'Movement'),
          t('وارد أجزاء', 'In (parts)'),
          t('منصرف أجزاء', 'Out (parts)'),
          t('الرصيد أجزاء', 'Balance (parts)'),
          t('المرجع', 'Reference'),
        ];
        final table = events.map((e) {
          final baseLabel = ProductMovement.label('${e['type']}', ar);
          final unrecorded = (e['unrecorded'] as num?)?.toInt() ?? 0;
          final label = unrecorded > 0
              ? (ar
                    ? '$baseLabel (منها $unrecorded بدون رصيد مسجل)'
                    : '$baseLabel ($unrecorded unrecorded)')
              : baseLabel;
          return [
            friendlyDate(e['at']),
            label,
            '${e['in']}',
            '${e['out']}',
            '${e['balance']}',
            shortDocumentRef(e['document'] as Json),
          ];
        }).toList();
        return Padding(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).width < 600 ? 16 : 24,
          ),
          child: AppAdaptivePane(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('movement-search'),
                controller: _searchCtrl,
                decoration: InputDecoration(
                  labelText: t(
                    'اكتب جزء من اسم الصنف أو الكود',
                    'Part of name or product code',
                  ),
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (s) => setState(() => query = s),
              ),
              if (query.isNotEmpty || selected == null)
                SizedBox(
                  height: 150,
                  child: ListView.builder(
                    itemCount: matchedProducts.length,
                    itemBuilder: (_, i) {
                      final p = matchedProducts[i];
                      return ListTile(
                        title: Text(p.name),
                        subtitle: Text(
                          '${p.data['source_id'] ?? ''}'
                              .trim()
                              .isNotEmpty
                              ? '${p.data['source_id']}'
                              : p.barcode,
                        ),
                        onTap: () => setState(() {
                          productId = p.id;
                          query = '';
                          _searchCtrl.clear();
                        }),
                      );
                    },
                  ),
                ),
              if (selected != null) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '${selected.name} · ${t('العلبة', 'Pack')} = ${selected.pack} ${t('جزء', 'parts')}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text(
                  t(
                    'الحركات المتسجلة في بيانات الصيدلية. الرصيد الافتتاحي محسوب بمطابقة الرصيد الحالي مع الحركات المتاحة؛ تاريخ فارمافلاي التفصيلي لسه غير متوفر. المرتجع المعزول لا يزوّد الرصيد.',
                    'Available shared-ledger movements. Opening balance is reconciled from current stock and known movements; detailed Pharmafly history is not available. Quarantined returns do not add stock.',
                  ),
                ),
                Text(
                  '${t('رصيد قبل الفترة المتاحة', 'Balance before available period')}: ${events.isEmpty ? selected.stock : events.first['before']} ${t('جزء', 'parts')} · ${t('رصيد فعلي حالي', 'Current physical stock')}: ${selected.stock} · ${t('متاح للبيع', 'Usable')}: ${selected.usable(DateTime.now())}',
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.date_range),
                      label: Text(
                        period == null
                            ? t('كل الفترة', 'All dates')
                            : '${period!.start.toString().substring(0, 10)} – ${period!.end.toString().substring(0, 10)}',
                      ),
                      onPressed: () async {
                        final p = await showDateRangePicker(
                          context: context,
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now(),
                          initialDateRange: period,
                        );
                        if (p != null) setState(() => period = p);
                      },
                    ),
                    if (period != null)
                      TextButton(
                        onPressed: () => setState(() => period = null),
                        child: Text(t('مسح الفترة', 'Clear dates')),
                      ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.download),
                      label: Text(t('تصدير', 'Export')),
                      onPressed: () async {
                        try {
                          await ReportExport.save(selected.name, headers, table);
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(userErrorText(e))),
                            );
                          }
                        }
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.print_outlined),
                      label: Text(t('طباعة', 'Print')),
                      onPressed: () async {
                        try {
                          await ReportExport.printRows(
                            selected.name,
                            headers,
                            table,
                            arabic: ar,
                          );
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(userErrorText(e))),
                            );
                          }
                        }
                      },
                    ),
                  ],
                ),
                Expanded(
                  child: events.isEmpty
                      ? Center(
                          child: Text(
                            t(
                              'مفيش حركات متاحة للصنف في الفترة دي.',
                              'No available movements in this period.',
                            ),
                          ),
                        )
                      : ReportTable(
                          headers: headers,
                          rows: table,
                          onRow: (i) => showDialog<void>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text(
                                ProductMovement.label(
                                  '${events[i]['type']}',
                                  ar,
                                ),
                              ),
                              content: SingleChildScrollView(
                                child: SelectableText(
                                  _document(events[i]['document'] as Json, ar),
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
              ] else
                Expanded(
                  child: Center(
                    child: Text(
                      t(
                        'اختار الصنف لعرض حركته. بيانات المعاينة مش حركات مسجّلة.',
                        'Choose a product. Preview rows are not posted movements.',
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

  String _document(Json d, bool ar) {
    final parts = <String>[
      '${documentTitle(d)} · ${shortDocumentRef(d)}',
      if (friendlyDate(d['at']).isNotEmpty) friendlyDate(d['at']),
      if ('${d['customer_name'] ?? ''}'.trim().isNotEmpty)
        '${ar ? 'العميل' : 'Customer'}: ${d['customer_name']}',
      if ('${d['supplier_name'] ?? ''}'.trim().isNotEmpty)
        '${ar ? 'المورد' : 'Supplier'}: ${d['supplier_name']}',
      if ('${d['reason'] ?? ''}'.trim().isNotEmpty)
        '${ar ? 'السبب' : 'Reason'}: ${d['reason']}',
      if (d['total_minor'] != null)
        '${ar ? 'الإجمالي' : 'Total'}: ${((d['total_minor'] as num) / 100).toStringAsFixed(2)} ج.م',
      for (final raw in (d['lines'] as List? ?? const []))
        if (raw is Map)
          '• ${raw['name'] ?? raw['product_id'] ?? 'صنف'} × ${raw['quantity']}',
    ];
    return parts.join('\n');
  }
}
