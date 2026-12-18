import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/localization.dart';
import '../models/order_model.dart';
import '../providers/app_provider.dart';
import '../providers/orders_provider.dart';
import '../widgets/order_card.dart';
import '../widgets/order_detail_view.dart';

class OrdersScreen extends StatelessWidget {
  const OrdersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final isDesktop = width >= 950;
    final ordersProvider = context.watch<OrdersProvider>();
    final app = context.watch<AppProvider>();
    final filtered = ordersProvider.filteredOrders;

    return Column(
      children: [
        // Top Filter Bar & Search
        _buildFilterBar(context, ordersProvider),

        // Content Area: Split View for Desktop, List for Mobile
        Expanded(
          child: isDesktop
              ? Row(
                  children: [
                    // Orders List Column
                    SizedBox(
                      width: 420,
                      child: _buildOrdersList(
                        context,
                        ordersProvider,
                        app,
                        filtered,
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    // Detail Column
                    Expanded(
                      child: ordersProvider.selectedOrder == null
                          ? _buildEmptyDetailPlaceholder(context)
                          : OrderDetailView(
                              order: ordersProvider.selectedOrder!,
                              onClose: () => ordersProvider.selectOrder(null),
                            ),
                    ),
                  ],
                )
              : _buildOrdersList(
                  context,
                  ordersProvider,
                  app,
                  filtered,
                  onSelectMobile: (order) {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (ctx) => Scaffold(
                          appBar: AppBar(
                            title: Text('طلب ${order.customerName}'),
                          ),
                          body: OrderDetailView(order: order),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildFilterBar(BuildContext context, OrdersProvider ordersProvider) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final statuses = [
      null, // All
      OrderStatus.newOrder,
      OrderStatus.confirmed,
      OrderStatus.preparing,
      OrderStatus.outForDelivery,
      OrderStatus.delivered,
      OrderStatus.cancelled,
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
        ),
      ),
      child: Column(
        children: [
          // Search input
          TextField(
            onChanged: ordersProvider.setSearchQuery,
            decoration: InputDecoration(
              hintText: context.tr('search_orders'),
              prefixIcon: Icon(Icons.search_rounded, size: 20),
              isDense: true,
              filled: true,
              fillColor: isDark
                  ? AppColors.surfaceDarkElevated
                  : Theme.of(context).colorScheme.surfaceContainerLow,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          SizedBox(height: 8),

          // Horizontal Status Filter Chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: statuses.map((status) {
                final isSelected = ordersProvider.statusFilter == status;
                final count = ordersProvider.getCount(status);
                final label = status == null
                    ? '${context.tr("all")} ($count)'
                    : '${_statusLabel(context, status)} ($count)';

                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: FilterChip(
                    label: Text(label),
                    selected: isSelected,
                    selectedColor: AppColors.status(
                      context,
                      status?.color ?? AppColors.primary,
                    ).background,
                    checkmarkColor: AppColors.status(
                      context,
                      status?.color ?? AppColors.primary,
                    ).foreground,
                    labelStyle: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 12,
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: isSelected
                          ? AppColors.status(
                              context,
                              status?.color ?? AppColors.primary,
                            ).foreground
                          : null,
                    ),
                    onSelected: (val) {
                      ordersProvider.setStatusFilter(
                        isSelected ? null : status,
                      );
                    },
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrdersList(
    BuildContext context,
    OrdersProvider ordersProvider,
    AppProvider app,
    List<OrderModel> orders, {
    ValueChanged<OrderModel>? onSelectMobile,
  }) {
    if (ordersProvider.isLoading) {
      return Center(child: CircularProgressIndicator());
    }

    if (orders.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.inbox_rounded,
              size: 54,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            SizedBox(height: 12),
            Text(
              'لا توجد طلبات في هذا القسم',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            SizedBox(height: 6),
            Text(
              'الطلبات الجديدة الواردة من موقع الصيدلية ستظهر هنا تلقائياً مباشرة.',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      itemCount: orders.length,
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemBuilder: (ctx, index) {
        final order = orders[index];
        final isSelected = ordersProvider.selectedOrder?.id == order.id;

        return OrderCard(
          order: order,
          isSelected: isSelected,
          currency: app.currency,
          onTap: () {
            ordersProvider.selectOrder(order);
            if (onSelectMobile != null) {
              onSelectMobile(order);
            }
          },
        );
      },
    );
  }

  Widget _buildEmptyDetailPlaceholder(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.touch_app_rounded,
              size: 48,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          SizedBox(height: 16),
          Text(
            'اختر طلباً من القائمة لمعاينته',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          SizedBox(height: 6),
          Text(
            '١. افتح الروشتة وراجعها.\n٢. ضيف الأدوية والكميات.\n٣. أكّد التفاصيل مع العميل على واتساب، وبعدها اطبع بون التوصيل.',
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  String _statusLabel(BuildContext context, OrderStatus status) {
    switch (status) {
      case OrderStatus.newOrder:
        return context.tr('new_order');
      case OrderStatus.confirmed:
        return context.tr('confirmed');
      case OrderStatus.preparing:
        return context.tr('preparing');
      case OrderStatus.outForDelivery:
        return context.tr('out_for_delivery');
      case OrderStatus.delivered:
        return context.tr('delivered');
      case OrderStatus.cancelled:
        return context.tr('cancelled');
    }
  }
}
