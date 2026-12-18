import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/pharmacy_rules.dart';
import '../data/shortage_report.dart';
import '../providers/app_provider.dart';
import '../services/report_export.dart';
import '../widgets/status_pill.dart';

/// تقرير النواقص: why each item is listed and how much to order.
class SmartShortagesView extends StatefulWidget {
  const SmartShortagesView({super.key});
  @override
  State<SmartShortagesView> createState() => _SmartShortagesViewState();
}

class _SmartShortagesViewState extends State<SmartShortagesView> {
  static const pageSize = 50;
  String tab = 'all'; // all | zero | below | fast
  String query = '';
  int page = 0;

  /// Catalog items that never sold, were never bought and never had stock
  /// (most of the PharmaFly list) stay hidden unless the owner asks.
  bool showNeverMoved = false;

  // Memoized report: rebuilt only when the ledger lists change.
  Object? _productsKey, _documentsKey, _offersKey;
  List<ShortageReportRow> _rows = const [];

  List<ShortageReportRow> _report() {
    final repo = context.read<SessionController>().repository;
    if (repo == null) return const [];
    if (!identical(_productsKey, repo.products) ||
        !identical(_documentsKey, repo.documents) ||
        !identical(_offersKey, repo.supplierOffers)) {
      _productsKey = repo.products;
      _documentsKey = repo.documents;
      _offersKey = repo.supplierOffers;
      _rows = ShortageReport.build(
        products: repo.products,
        documents: repo.documents,
        supplierOffers: repo.supplierOffers,
      );
    }
    return _rows;
  }

  Future<void> _copy(String text, String done) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
    }
  }

  /// Saves the shown rows as a file Excel opens, and says where it went.
  Future<void> _saveExcel(List<ShortageReportRow> rows) async {
    final lines = ShortageReport.excelOrder(
      rows,
    ).trimRight().split('\n').map((l) => l.split('\t')).toList();
    final today = DateTime.now().toIso8601String().substring(0, 10);
    String? path;
    try {
      path = await ReportExport.save(
        'حفظ طلبية النواقص',
        lines.first,
        lines.skip(1).toList(),
        fileName: 'طلبية-نواقص-$today.csv',
      );
    } catch (_) {
      // No save dialog on this device (web/mobile): fall back to copying.
      await _copy(
        ShortageReport.excelOrder(rows),
        'الجهاز ده مش بيدعم حفظ الملفات، فنسخنا الجدول. الصقه في Excel (Ctrl+V).',
      );
      return;
    }
    if (!mounted || path == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('اتحفظ الملف هنا:\n$path\nافتحه بـ Excel.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<SessionController>().repository;
    final pharmacyName = context.watch<AppProvider>().pharmacyName;
    if (repo == null) {
      return const Center(child: Text('سجّل الدخول الأول.'));
    }
    // Decide by the width this view really gets: on a tablet or small laptop
    // the sidebar leaves too little room for the table's columns.
    return LayoutBuilder(
      builder: (context, box) => ListenableBuilder(
        listenable: repo,
        builder: (context, _) {
          final everything = _report();
          final neverMoved = everything.where((r) => !r.moved).length;
          final all = showNeverMoved
              ? everything
              : everything.where((r) => r.moved).toList();
          Widget neverMovedChip() => FilterChip(
            key: const ValueKey('shortages-never-moved'),
            label: Text('أصناف عمرها ما اتباعت ولا اتشرت ($neverMoved)'),
            tooltip:
                'أصناف موجودة في الكتالوج بس، رصيدها صفر ومالهاش بيع ولا شرا. مستخبية عشان القايمة تبقى للمهم بس.',
            selected: showNeverMoved,
            onSelected: (v) => setState(() {
              showNeverMoved = v;
              page = 0;
            }),
          );
          int count(ShortageReason r) =>
              all.where((e) => e.line.reason == r).length;
          final tokens = searchText(
            query,
          ).split(' ').where((s) => s.isNotEmpty).toList();
          final filtered = all.where((r) {
            final okTab = switch (tab) {
              'zero' => r.line.reason == ShortageReason.outOfStock,
              'below' => r.line.reason == ShortageReason.belowMinimum,
              'fast' => r.line.reason == ShortageReason.fastMoving,
              _ => true,
            };
            if (!okTab) return false;
            if (tokens.isEmpty) return true;
            final text = searchText('${r.line.name} ${r.line.supplier}');
            return tokens.every(text.contains);
          }).toList();
          final pages = (filtered.length + pageSize - 1) ~/ pageSize;
          if (page >= pages) page = pages == 0 ? 0 : pages - 1;
          final shown = filtered.skip(page * pageSize).take(pageSize).toList();

          // Phones: one scrolling list (filters, search, actions, then one card
          // per item) so the items get the whole screen, even in landscape.
          if (MediaQuery.sizeOf(context).width < 950 || box.maxWidth < 1000) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: ListView(
                key: const ValueKey('smart-shortages-cards'),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final f in [
                          ('all', 'الكل (${all.length})'),
                          (
                            'zero',
                            'رصيد صفر (${count(ShortageReason.outOfStock)})',
                          ),
                          (
                            'below',
                            'أقل من الحد (${count(ShortageReason.belowMinimum)})',
                          ),
                          (
                            'fast',
                            'سحب مرتفع (${count(ShortageReason.fastMoving)})',
                          ),
                        ])
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            child: ChoiceChip(
                              label: Text(f.$2),
                              selected: tab == f.$1,
                              onSelected: (_) => setState(() {
                                tab = f.$1;
                                page = 0;
                              }),
                            ),
                          ),
                        if (neverMoved > 0) neverMovedChip(),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('shortages-search'),
                    onChanged: (v) => setState(() {
                      query = v;
                      page = 0;
                    }),
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixIcon: Icon(Icons.search),
                      hintText: 'ابحث باسم الصنف أو المورد',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          key: const ValueKey('copy-whatsapp-order'),
                          onPressed: filtered.isEmpty
                              ? null
                              : () => _copy(
                                  ShortageReport.whatsappOrder(
                                    filtered,
                                    pharmacyName: pharmacyName,
                                  ),
                                  'اتنسخت الطلبية كنص. افتحي شات الموزع على واتساب واعملي لصق.',
                                ),
                          icon: const Icon(Icons.chat_outlined),
                          label: const Text('نسخ للواتساب'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const ValueKey('copy-excel-order'),
                          onPressed: filtered.isEmpty
                              ? null
                              : () => _saveExcel(filtered),
                          icon: const Icon(Icons.table_view_outlined),
                          label: const Text('ملف Excel'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (filtered.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'مفيش نواقص في الفلتر ده. كل الأصناف فوق حد الطلب.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  for (final r in shown) _ShortageCard(row: r),
                  if (pages > 1)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: 'الصفحة السابقة',
                          onPressed: page > 0
                              ? () => setState(() => page--)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                        Flexible(
                          child: Text(
                            'صفحة ${page + 1} من $pages · ${filtered.length} صنف',
                          ),
                        ),
                        IconButton(
                          tooltip: 'الصفحة التالية',
                          onPressed: page + 1 < pages
                              ? () => setState(() => page++)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                      ],
                    ),
                ],
              ),
            );
          }

          return Directionality(
            textDirection: TextDirection.rtl,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text(
                    'الأصناف اللي محتاجة تتطلب، وسبب ظهور كل صنف، والكمية المقترحة على أساس مبيعات آخر 30 يوم.',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<String>(
                        segments: [
                          ButtonSegment(
                            value: 'all',
                            label: Text('الكل (${all.length})'),
                          ),
                          ButtonSegment(
                            value: 'zero',
                            label: Text(
                              'رصيد صفر (${count(ShortageReason.outOfStock)})',
                            ),
                          ),
                          ButtonSegment(
                            value: 'below',
                            label: Text(
                              'أقل من الحد الأدنى (${count(ShortageReason.belowMinimum)})',
                            ),
                          ),
                          ButtonSegment(
                            value: 'fast',
                            label: Text(
                              'سحب مرتفع (${count(ShortageReason.fastMoving)})',
                            ),
                          ),
                        ],
                        selected: {tab},
                        onSelectionChanged: (s) => setState(() {
                          tab = s.first;
                          page = 0;
                        }),
                      ),
                      if (neverMoved > 0) neverMovedChip(),
                      SizedBox(
                        width: 280,
                        child: TextField(
                          key: const ValueKey('shortages-search'),
                          onChanged: (v) => setState(() {
                            query = v;
                            page = 0;
                          }),
                          decoration: const InputDecoration(
                            isDense: true,
                            prefixIcon: Icon(Icons.search),
                            hintText: 'ابحث باسم الصنف أو المورد',
                          ),
                        ),
                      ),
                      FilledButton.icon(
                        key: const ValueKey('copy-whatsapp-order'),
                        onPressed: filtered.isEmpty
                            ? null
                            : () => _copy(
                                ShortageReport.whatsappOrder(
                                  filtered,
                                  pharmacyName: pharmacyName,
                                ),
                                'اتنسخت الطلبية كنص. افتحي شات الموزع على واتساب واعملي لصق (Ctrl+V).',
                              ),
                        icon: const Icon(Icons.chat_outlined),
                        label: const Text('نسخ طلبية الشراء (واتساب)'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('copy-excel-order'),
                        onPressed: filtered.isEmpty
                            ? null
                            : () => _saveExcel(filtered),
                        icon: const Icon(Icons.table_view_outlined),
                        label: const Text('حفظ ملف Excel'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'مفيش نواقص في الفلتر ده. كل الأصناف فوق حد الطلب.',
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: DataTable(
                              key: const ValueKey('smart-shortages-table'),
                              // Tight spacing so all columns fit a laptop
                              // or a landscape tablet next to the sidebar.
                              columnSpacing: 20,
                              horizontalMargin: 12,
                              border: TableBorder.all(
                                color: const Color(0xFFCBD5E1),
                                width: 1.5,
                              ),
                              columns: const [
                                DataColumn(label: Text('اسم الصنف')),
                                DataColumn(label: Text('سبب النقص')),
                                DataColumn(label: Text('الرصيد')),
                                DataColumn(label: Text('حد الطلب')),
                                DataColumn(label: Text('البيع الشهري')),
                                DataColumn(label: Text('اطلب')),
                                DataColumn(label: Text('المورد / أفضل خصم')),
                              ],
                              rows: [
                                for (var i = 0; i < shown.length; i++)
                                  DataRow(
                                    color: WidgetStatePropertyAll(
                                      i.isEven
                                          ? Colors.white
                                          : const Color(0xFFF8FAFC),
                                    ),
                                    cells: [
                                      DataCell(
                                        Text(
                                          shown[i].line.name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      DataCell(
                                        StatusPill(
                                          shown[i].reason,
                                          tone:
                                              shown[i].line.reason ==
                                                  ShortageReason.outOfStock
                                              ? PillTone.bad
                                              : PillTone.warn,
                                        ),
                                      ),
                                      DataCell(Text(shown[i].stockLabel)),
                                      DataCell(Text(shown[i].minimumLabel)),
                                      DataCell(Text(shown[i].monthlyLabel)),
                                      DataCell(
                                        Text(
                                          shown[i].suggestedLabel,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      DataCell(Text(shown[i].supplierLabel)),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        ),
                ),
                if (pages > 1)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: 'الصفحة السابقة',
                          onPressed: page > 0
                              ? () => setState(() => page--)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                        Text(
                          'صفحة ${page + 1} من $pages · ${filtered.length} صنف',
                        ),
                        IconButton(
                          tooltip: 'الصفحة التالية',
                          onPressed: page + 1 < pages
                              ? () => setState(() => page++)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// One shortage on a phone: what it is, why, and how much to order.
class _ShortageCard extends StatelessWidget {
  final ShortageReportRow row;
  const _ShortageCard({required this.row});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget fact(String label, String value, {bool strong = false}) => Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label: ',
            style: TextStyle(color: muted),
          ),
          TextSpan(
            text: value,
            style: TextStyle(
              fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    row.line.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                StatusPill(
                  row.reason,
                  tone: row.line.reason == ShortageReason.outOfStock
                      ? PillTone.bad
                      : PillTone.warn,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                fact('الرصيد', row.stockLabel),
                fact('حد الطلب', row.minimumLabel),
                fact('البيع الشهري', row.monthlyLabel),
              ],
            ),
            const SizedBox(height: 6),
            fact('اطلب', row.suggestedLabel, strong: true),
            if (row.supplierLabel.trim().isNotEmpty &&
                row.supplierLabel.trim() != '—') ...[
              const SizedBox(height: 4),
              fact('المورد / أفضل خصم', row.supplierLabel),
            ],
          ],
        ),
      ),
    );
  }
}
