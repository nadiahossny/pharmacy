import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/ledger.dart' show Json;
import '../data/pharmacy_rules.dart' show ShortageReason;
import '../data/pharmacy_repository.dart';
import '../data/shortage_report.dart';
import '../models/medicine_model.dart';
import '../providers/app_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/orders_provider.dart';
import '../widgets/app_layout.dart';
import '../widgets/pharmacy_shortcuts.dart';
import '../widgets/tap_card.dart';
import '../core/workflow_guide.dart';
import 'pharmafly_import_screen.dart';
import 'purchase_invoice_screen.dart';

class DashboardScreen extends StatefulWidget {
  final ValueChanged<int> onNavigate;

  /// Opens a section of الفواتير وإدارة الصيدلية (e.g. sync).
  final ValueChanged<WorkbenchSection>? onOpenWorkbench;
  const DashboardScreen({
    super.key,
    required this.onNavigate,
    this.onOpenWorkbench,
  });
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  // Filtering and sorting 22k catalog items on every rebuild (each sync
  // notifies several times) made the dashboard stutter, so the result is
  // kept until the catalog or the search text changes.
  List<MedicineModel>? _lowStockSource;
  String? _lowStockQuery;
  List<MedicineModel> _lowStockResult = const [];

  /// Lowest stock first. Without a search, items that were never stocked
  /// (catalog-only rows from the PharmaFly items report, most of the 22k)
  /// are left out so the list shows what really ran low.
  List<MedicineModel> _lowStock(List<MedicineModel> all, String query) {
    if (identical(all, _lowStockSource) && query == _lowStockQuery) {
      return _lowStockResult;
    }
    final needle = searchText(query);
    var list = needle.isEmpty
        ? all
              .where(
                (m) =>
                    m.stockQuantity > 0 ||
                    m.undatedQuantity > 0 ||
                    m.expiredQuantity > 0 ||
                    m.batches.isNotEmpty,
              )
              .toList()
        : all
              .where(
                (m) => searchText('${m.name} ${m.nameAr ?? ''} ${m.barcode ?? ''}')
                    .contains(needle),
              )
              .toList();
    if (needle.isEmpty && list.isEmpty) list = List.of(all);
    list.sort((a, b) => a.stockQuantity.compareTo(b.stockQuantity));
    _lowStockSource = all;
    _lowStockQuery = query;
    return _lowStockResult = list;
  }

  // Items that really need ordering (same rules as the shortages screen),
  // memoized by the ledger lists so syncs don't redo 22k products.
  Object? _toOrderProducts, _toOrderDocs, _toOrderOffers;
  ({int total, int zero}) _toOrder = (total: 0, zero: 0);

  ({int total, int zero}) _toOrderCounts(PharmacyRepository repo) {
    if (identical(_toOrderProducts, repo.products) &&
        identical(_toOrderDocs, repo.documents) &&
        identical(_toOrderOffers, repo.supplierOffers)) {
      return _toOrder;
    }
    _toOrderProducts = repo.products;
    _toOrderDocs = repo.documents;
    _toOrderOffers = repo.supplierOffers;
    final rows = ShortageReport.build(
      products: repo.products,
      documents: repo.documents,
      supplierOffers: repo.supplierOffers,
    ).where((r) => r.moved);
    return _toOrder = (
      total: rows.length,
      zero: rows.where((r) => r.line.reason == ShortageReason.outOfStock).length,
    );
  }

  List<Json>? _returnsSource;
  int _returnsLen = -1;
  String? _returnsDayKey;
  int _returnsTotal = 0;

  int _todayReturns(List<Json> docs, String dayKey) {
    if (identical(docs, _returnsSource) &&
        docs.length == _returnsLen &&
        dayKey == _returnsDayKey) {
      return _returnsTotal;
    }
    var sum = 0;
    for (final d in docs) {
      if (d['type'] != 'customer_return') continue;
      final localDay = DateTime.tryParse(
        d['at'] as String? ?? '',
      )?.toLocal().toIso8601String();
      if (localDay != null && localDay.startsWith(dayKey)) {
        sum += d['total_minor'] as int? ?? 0;
      }
    }
    _returnsSource = docs;
    _returnsLen = docs.length;
    _returnsDayKey = dayKey;
    return _returnsTotal = sum;
  }

  List<Json>? _queueSource;
  int _queueLen = -1;
  int _pendingTotal = 0;

  int _pendingCount(List<Json> queue) {
    if (identical(queue, _queueSource) && queue.length == _queueLen) {
      return _pendingTotal;
    }
    var n = 0;
    for (final r in queue) {
      if (r['state'] != 'synced') n++;
    }
    _queueSource = queue;
    _queueLen = queue.length;
    return _pendingTotal = n;
  }

  String query = '';
  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppProvider>();
    final orders = context.watch<OrdersProvider>();
    final inventory = context.watch<InventoryProvider>();
    final repo = context.watch<SessionController>().repository!;
    final colors = Theme.of(context).colorScheme;
    final today = DateTime.now();
    final dayKey = today.toIso8601String().substring(0, 10);
    final todayOrders = orders.orders.where(
      (o) =>
          o.createdAt.year == today.year &&
          o.createdAt.month == today.month &&
          o.createdAt.day == today.day,
    );
    final todayReturns = _todayReturns(repo.documents, dayKey);
    final todaySales =
        todayOrders.fold(0.0, (sum, o) => sum + o.netTotal) -
        todayReturns / 100;
    final pending = _pendingCount(repo.queue);
    final toOrder = _toOrderCounts(repo);
    final medicines = _lowStock(inventory.medicines, query);

    return LayoutBuilder(
      builder: (context, box) {
        final inset = box.maxWidth < 600 ? AppSpace.lg : AppSpace.xl;
        final compact = AppSpace.compact(context, box.maxWidth);
        // Phones (the bottom-nav / rail layout): no tagline, no shortcut
        // hints, and no buttons that repeat the navigation bar.
        final phone = MediaQuery.sizeOf(context).width < 950;
        return SingleChildScrollView(
          key: const ValueKey('dashboard-scroll'),
          padding: EdgeInsets.all(inset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppResponsiveRow(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          app.pharmacyName,
                          key: const ValueKey('dashboard-heading'),
                          style:
                              (phone
                                      ? Theme.of(context).textTheme.titleLarge
                                      : Theme.of(
                                          context,
                                        ).textTheme.headlineSmall)
                                  ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        if (!phone) ...[
                          const SizedBox(height: AppSpace.xs),
                          Text(
                            t(
                              'شغل النهارده، كله في مكان واحد.',
                              'Today’s pharmacy activity, at a glance.',
                            ),
                            style: TextStyle(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpace.xl),
                  FilledButton.icon(
                    onPressed: () => widget.onNavigate(2),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(t('بيع جديد', 'New sale')),
                  ),
                ],
              ),
              SizedBox(height: phone ? AppSpace.md : AppSpace.xl),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  if (repo.owner) ...[
                    OutlinedButton.icon(
                      icon: const Icon(Icons.receipt_long_outlined),
                      onPressed: () => openPharmacyPage(
                        context,
                        const PurchaseInvoiceScreen(),
                        title: t(
                          'فاتورة مشتريات (Ctrl+B)',
                          'Purchase Invoice (Ctrl+B)',
                        ),
                        navigate: widget.onNavigate,
                      ),
                      label: Text(
                        phone
                            ? t('فاتورة مشتريات', 'Purchase invoice')
                            : t(
                                'فاتورة مشتريات (Ctrl+B)',
                                'Purchase invoice (Ctrl+B)',
                              ),
                      ),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.add_box_outlined),
                      onPressed: () => widget.onNavigate(6),
                      label: Text(t('إضافة بضاعة', 'Receive stock')),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.cloud_upload_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const PharmaflyImportScreen(),
                        ),
                      ),
                      label: Text(
                        t('استيراد بيانات فارمافلاي', 'Import PharmaFly Data'),
                      ),
                    ),
                  ],
                  if (!phone) ...[
                    TextButton.icon(
                      icon: const Icon(Icons.inventory_2_outlined),
                      onPressed: () => widget.onNavigate(7),
                      label: Text(t('النواقص', 'Shortages')),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.event_busy_outlined),
                      onPressed: () => widget.onNavigate(8),
                      label: Text(t('الصلاحية', 'Expiry')),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpace.lg),
              LayoutBuilder(
                builder: (context, metricsBox) {
                  final columns = compact
                      ? 1
                      : metricsBox.maxWidth >= 920
                      ? 4
                      : metricsBox.maxWidth >= 540
                      ? 2
                      : 1;
                  final width =
                      (metricsBox.maxWidth - AppSpace.lg * (columns - 1)) /
                      columns;
                  final cards = <Widget>[
                    _metric(
                      context,
                      width,
                      t('مبيعات النهارده', 'Today’s sales'),
                      '${todaySales.toStringAsFixed(2)} ${app.currency}',
                      t(
                        '${todayOrders.length} فاتورة • بعد المرتجعات',
                        '${todayOrders.length} invoices • after returns',
                      ),
                      Icons.payments_outlined,
                      AppColors.statusDelivered,
                      onTap: () => widget.onNavigate(1),
                      hint: t('افتح الفواتير', 'Open invoices'),
                    ),
                    _metric(
                      context,
                      width,
                      t('أصناف محتاجة تتطلب', 'Items to order'),
                      '${toOrder.total}',
                      t(
                        '${toOrder.zero} منهم رصيدهم صفر • افتح النواقص',
                        '${toOrder.zero} out of stock • open Shortages',
                      ),
                      Icons.inventory_2_outlined,
                      AppColors.statusNew,
                      onTap: () => widget.onNavigate(7),
                      hint: t('افتح النواقص', 'Open shortages'),
                    ),
                    _metric(
                      context,
                      width,
                      t('تنبيهات الصلاحية', 'Expiry alerts'),
                      '${inventory.expiringSoonBatches.length}',
                      t(
                        'منتهية أو فاضل ٩٠ يوم',
                        'Expired or due within 90 days',
                      ),
                      Icons.event_busy_outlined,
                      AppColors.statusCancelled,
                      onTap: () => widget.onNavigate(8),
                      hint: t('افتح تقرير الصلاحية', 'Open expiry report'),
                    ),
                    _metric(
                      context,
                      width,
                      t('حركات مستنية المزامنة', 'Pending sync'),
                      '$pending',
                      t(
                        'تابعها من التجربة والمزامنة',
                        'Review in Trial / sync',
                      ),
                      Icons.cloud_upload_outlined,
                      AppColors.primary,
                      onTap: widget.onOpenWorkbench == null
                          ? null
                          : () =>
                                widget.onOpenWorkbench!(WorkbenchSection.sync),
                      hint: t('افتح التجربة والمزامنة', 'Open trial / sync'),
                    ),
                  ];
                  return Column(
                    children: [
                      for (var row = 0; row < cards.length; row += columns) ...[
                        if (row > 0) const SizedBox(height: AppSpace.lg),
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (
                                var column = 0;
                                column < columns;
                                column++
                              ) ...[
                                if (column > 0)
                                  const SizedBox(width: AppSpace.lg),
                                cards[row + column],
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: AppSpace.xl),
              _panel(
                context,
                key: const ValueKey('dashboard-inventory'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.all(inset),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AppResponsiveRow(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      t('المخزون الحالي', 'Current inventory'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    const SizedBox(height: AppSpace.xs),
                                    Text(
                                      t(
                                        '${inventory.medicines.length} صنف • الأقل في المخزون الأول',
                                        '${inventory.medicines.length} products • lowest stock first',
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: AppSpace.lg),
                              OutlinedButton.icon(
                                onPressed: () => widget.onNavigate(3),
                                icon: const Icon(Icons.inventory_2_outlined),
                                label: Text(t('فتح المخزن', 'Open inventory')),
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpace.lg),
                          TextField(
                            onChanged: (value) => setState(() => query = value),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search_rounded),
                              labelText: t(
                                'دوّر بالاسم أو الباركود',
                                'Search by name or barcode',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (inventory.isLoading)
                      const LinearProgressIndicator()
                    else if (medicines.isEmpty)
                      Padding(
                        padding: EdgeInsets.all(inset),
                        child: Text(
                          query.isEmpty
                              ? t(
                                  'لسه مفيش أصناف. افتح المخزن عشان تضيف أول صنف.',
                                  'No products yet. Open inventory to add your first product.',
                                )
                              : t(
                                  'مفيش أصناف بالبحث ده. جرّب اسم أو باركود تاني.',
                                  'No matching products. Try another name or barcode.',
                                ),
                        ),
                      )
                    else if (compact || box.maxWidth < 850)
                      for (final medicine in medicines.take(6))
                        Padding(
                          padding: EdgeInsetsDirectional.fromSTEB(
                            inset,
                            0,
                            inset,
                            AppSpace.lg,
                          ),
                          child: _medicineCard(context, medicine, app),
                        )
                    else
                      LayoutBuilder(
                        builder: (context, tableBox) => SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: tableBox.maxWidth,
                            ),
                            child: DataTable(
                              horizontalMargin: inset,
                              columnSpacing: AppSpace.xl,
                              dataRowMinHeight: 64,
                              dataRowMaxHeight: 80,
                              columns: [
                                DataColumn(label: Text(t('الصنف', 'Product'))),
                                DataColumn(
                                  label: Text(t('الباركود', 'Barcode')),
                                ),
                                DataColumn(
                                  label: Text(t('الرصيد', 'Stock')),
                                  numeric: true,
                                ),
                                DataColumn(
                                  label: Text(t('حد الطلب', 'Reorder at')),
                                  numeric: true,
                                ),
                                DataColumn(
                                  label: Text(t('سعر الوحدة', 'Unit price')),
                                  numeric: true,
                                ),
                                DataColumn(label: Text(t('الحالة', 'Status'))),
                              ],
                              rows: medicines
                                  .take(6)
                                  .map(
                                    (m) => DataRow(
                                      cells: [
                                        DataCell(
                                          SizedBox(
                                            width: 200,
                                            child: Tooltip(
                                              message: m.displayName,
                                              child: Text(
                                                app.isArabic &&
                                                        (m.nameAr?.isNotEmpty ??
                                                            false)
                                                    ? m.nameAr!
                                                    : m.name,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ),
                                        ),
                                        DataCell(
                                          Text(
                                            m.barcode ?? '—',
                                            textDirection: TextDirection.ltr,
                                          ),
                                        ),
                                        DataCell(Text('${m.stockQuantity}')),
                                        DataCell(Text('${m.minStockAlert}')),
                                        DataCell(
                                          Text(
                                            '${m.price.toStringAsFixed(2)} ${app.currency}',
                                          ),
                                        ),
                                        DataCell(_stockBadge(context, m)),
                                      ],
                                    ),
                                  )
                                  .toList(),
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.all(inset),
                      child: Text(
                        t(
                          'عرض ${medicines.take(6).length} من ${medicines.length} صنف. افتح المخزن لكل الأصناف والتشغيلات.',
                          'Showing ${medicines.take(6).length} of ${medicines.length} products. Open inventory for all products and batches.',
                        ),
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.xl),
              _panel(
                context,
                child: Padding(
                  padding: EdgeInsets.all(inset),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AppResponsiveRow(
                        children: [
                          Expanded(
                            child: Text(
                              t('آخر فواتير البيع', 'Recent sales'),
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          TextButton(
                            onPressed: () => widget.onNavigate(1),
                            child: Text(t('كل الفواتير', 'All invoices')),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpace.lg),
                      if (orders.orders.isEmpty)
                        Text(
                          t(
                            'لسه مفيش فواتير بيع. اضغط «بيع جديد» عشان تبدأ.',
                            'No sales yet. Select New sale to get started.',
                          ),
                          style: TextStyle(color: colors.onSurfaceVariant),
                        )
                      else
                        for (final order in orders.orders.take(5))
                          Padding(
                            padding: const EdgeInsets.only(bottom: AppSpace.sm),
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(order.customerName),
                              subtitle: Text(
                                '${order.netTotal.toStringAsFixed(2)} ${app.currency}',
                              ),
                              trailing: Icon(
                                app.isArabic
                                    ? Icons.chevron_left_rounded
                                    : Icons.chevron_right_rounded,
                              ),
                              onTap: () {
                                orders.selectOrder(order);
                                widget.onNavigate(1);
                              },
                            ),
                          ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _panel(BuildContext context, {Key? key, required Widget child}) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: key,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: .035),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _metric(
    BuildContext context,
    double width,
    String title,
    String value,
    String detail,
    IconData icon,
    Color color, {
    VoidCallback? onTap,
    String? hint,
  }) {
    final colors = Theme.of(context).colorScheme;
    final status = AppColors.status(context, color);
    return SizedBox(
      width: width,
      child: _panel(
        context,
        child: TapCard(
          onTap: onTap,
          hint: hint,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Container(
                      padding: const EdgeInsets.all(AppSpace.sm),
                      decoration: BoxDecoration(
                        color: status.background,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(icon, color: status.foreground, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.md),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: AppSpace.xs),
                Text(
                  detail,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (onTap != null && hint != null) TapCardHint(hint),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _stockBadge(BuildContext context, MedicineModel m) {
    final status = AppColors.status(context, m.stockColor);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        color: status.background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        m.needsExpiryDate
            ? t('محتاج تاريخ صلاحية', 'Needs expiry date')
            : m.isOutOfStock
            ? t('خلصان', 'Out of stock')
            : m.isLowStock
            ? t('قرب يخلص', 'Low stock')
            : t('متوفر', 'In stock'),
        style: TextStyle(
          fontSize: 12,
          color: status.foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _medicineCard(BuildContext context, MedicineModel m, AppProvider app) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppSpace.lg),
      decoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            app.isArabic && (m.nameAr?.isNotEmpty ?? false)
                ? m.nameAr!
                : m.name,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            t(
              'الرصيد: ${m.stockQuantity} • حد الطلب: ${m.minStockAlert}',
              'Stock: ${m.stockQuantity} • Reorder at: ${m.minStockAlert}',
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: AppSpace.md,
            runSpacing: AppSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _stockBadge(context, m),
              Text('${m.price.toStringAsFixed(2)} ${app.currency}'),
            ],
          ),
        ],
      ),
    );
  }
}
