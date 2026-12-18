import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/supabase_service.dart';
import '../data/ledger.dart';
import '../data/pharmacy_repository.dart';
import '../models/order_item_model.dart';
import '../models/order_model.dart';

class OrdersProvider extends ChangeNotifier {
  List<OrderModel> _orders = [];
  bool _isLoading = false;
  String _searchQuery = '';
  OrderStatus? _statusFilter;
  OrderModel? _selectedOrder;
  int _newOrdersCount = 0;
  PharmacyRepository? _repo;
  List<Json>? _sourceDocuments;
  int _sourceDocCount = -1;

  List<OrderModel> get orders => _orders;
  bool get isLoading => _isLoading;
  String get searchQuery => _searchQuery;
  OrderStatus? get statusFilter => _statusFilter;
  OrderModel? get selectedOrder => _selectedOrder;
  int get newOrdersCount => _newOrdersCount;

  List<OrderModel> get filteredOrders {
    return _orders.where((order) {
      if (_statusFilter != null && order.status != _statusFilter) {
        return false;
      }
      if (_searchQuery.isNotEmpty) {
        final q = _searchQuery.toLowerCase();
        final matchName = order.customerName.toLowerCase().contains(q);
        final matchPhone = order.phone.contains(q);
        final matchId = order.id.toLowerCase().contains(q);
        if (!matchName && !matchPhone && !matchId) return false;
      }
      return true;
    }).toList();
  }

  // Counts for each status tab
  int getCount(OrderStatus? status) {
    if (status == null) return _orders.length;
    return _orders.where((o) => o.status == status).length;
  }

  OrdersProvider() {
    _repo = SupabaseService.instance.repository;
    _repo?.addListener(_onRepository);
    loadOrders();
  }

  void _onRepository() {
    final repo = SupabaseService.instance.repository;
    if (!identical(repo, _repo)) {
      _repo?.removeListener(_onRepository);
      _repo = repo;
      _repo?.addListener(_onRepository);
    }
    if (repo == null) return;
    if (identical(repo.documents, _sourceDocuments) &&
        repo.documents.length == _sourceDocCount) {
      return;
    }
    loadOrders(silent: true);
  }

  Future<void> loadOrders({bool silent = false}) async {
    if (!silent) {
      _isLoading = true;
      notifyListeners();
    }

    try {
      final repo = SupabaseService.instance.repository;
      _sourceDocuments = repo?.documents;
      _sourceDocCount = repo?.documents.length ?? -1;
      final fetched = await SupabaseService.instance.fetchOrders();
      _orders = fetched;
      _newOrdersCount = _orders
          .where((o) => o.status == OrderStatus.newOrder)
          .length;

      // Maintain selected order reference if still exists
      if (_selectedOrder != null) {
        final found = _orders.where((o) => o.id == _selectedOrder!.id);
        _selectedOrder = found.isNotEmpty ? found.first : null;
      }
    } catch (e) {
      debugPrint('Error loading orders: $e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void selectOrder(OrderModel? order) {
    _selectedOrder = order;
    notifyListeners();
  }

  void setStatusFilter(OrderStatus? status) {
    _statusFilter = status;
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  // Update order status with instant optimistic update
  Future<void> updateStatus(String orderId, OrderStatus newStatus) async {
    final index = _orders.indexWhere((o) => o.id == orderId);
    if (index == -1) return;

    final updated = _orders[index].copyWith(
      status: newStatus,
      updatedAt: DateTime.now(),
    );

    _orders[index] = updated;
    if (_selectedOrder?.id == orderId) {
      _selectedOrder = updated;
    }
    _newOrdersCount = _orders
        .where((o) => o.status == OrderStatus.newOrder)
        .length;
    notifyListeners();

    // Persist to database
    await SupabaseService.instance.updateOrderStatus(orderId, newStatus);
  }

  // Assign delivery driver
  Future<void> assignDriver(String orderId, String driverName) async {
    final index = _orders.indexWhere((o) => o.id == orderId);
    if (index == -1) return;

    final updated = _orders[index].copyWith(assignedDriver: driverName);
    _orders[index] = updated;
    if (_selectedOrder?.id == orderId) {
      _selectedOrder = updated;
    }
    notifyListeners();

    await SupabaseService.instance.updateOrderDetails(
      orderId: orderId,
      totalAmount: updated.totalAmount,
      deliveryFee: updated.deliveryFee,
      discount: updated.discount,
      assignedDriver: driverName,
    );
  }

  // Add dispensed medication item to order
  Future<void> addItemToOrder(String orderId, OrderItemModel item) async {
    final index = _orders.indexWhere((o) => o.id == orderId);
    if (index == -1) return;

    final currentOrder = _orders[index];
    final updatedItems = List<OrderItemModel>.from(currentOrder.items)
      ..add(item);
    final newItemsTotal = updatedItems.fold(
      0.0,
      (sum, i) => sum + i.totalPrice,
    );

    final updatedOrder = currentOrder.copyWith(
      items: updatedItems,
      totalAmount: newItemsTotal,
      updatedAt: DateTime.now(),
    );

    _orders[index] = updatedOrder;
    if (_selectedOrder?.id == orderId) {
      _selectedOrder = updatedOrder;
    }
    notifyListeners();

    await SupabaseService.instance.updateOrderDetails(
      orderId: orderId,
      totalAmount: newItemsTotal,
      deliveryFee: updatedOrder.deliveryFee,
      discount: updatedOrder.discount,
      items: updatedItems,
    );
  }

  // Remove dispensed item from order
  Future<void> removeItemFromOrder(String orderId, String itemId) async {
    final index = _orders.indexWhere((o) => o.id == orderId);
    if (index == -1) return;

    final currentOrder = _orders[index];
    final updatedItems = currentOrder.items
        .where((i) => i.id != itemId)
        .toList();
    final newItemsTotal = updatedItems.fold(
      0.0,
      (sum, i) => sum + i.totalPrice,
    );

    final updatedOrder = currentOrder.copyWith(
      items: updatedItems,
      totalAmount: newItemsTotal,
      updatedAt: DateTime.now(),
    );

    _orders[index] = updatedOrder;
    if (_selectedOrder?.id == orderId) {
      _selectedOrder = updatedOrder;
    }
    notifyListeners();

    await SupabaseService.instance.updateOrderDetails(
      orderId: orderId,
      totalAmount: newItemsTotal,
      deliveryFee: updatedOrder.deliveryFee,
      discount: updatedOrder.discount,
      items: updatedItems,
    );
  }

  // Update order financial summary (Delivery fee, Discount, Payment status)
  Future<void> updateFinancials({
    required String orderId,
    required double deliveryFee,
    required double discount,
    required String paymentStatus,
    required String paymentMethod,
    String? adminNotes,
  }) async {
    final index = _orders.indexWhere((o) => o.id == orderId);
    if (index == -1) return;

    final currentOrder = _orders[index];
    final updatedOrder = currentOrder.copyWith(
      deliveryFee: deliveryFee,
      discount: discount,
      paymentStatus: paymentStatus,
      paymentMethod: paymentMethod,
      adminNotes: adminNotes,
      updatedAt: DateTime.now(),
    );

    _orders[index] = updatedOrder;
    if (_selectedOrder?.id == orderId) {
      _selectedOrder = updatedOrder;
    }
    notifyListeners();

    await SupabaseService.instance.updateOrderDetails(
      orderId: orderId,
      totalAmount: updatedOrder.totalAmount,
      deliveryFee: deliveryFee,
      discount: discount,
      paymentStatus: paymentStatus,
      paymentMethod: paymentMethod,
      adminNotes: adminNotes,
    );
  }

  // Launch WhatsApp with contextual message to customer
  Future<void> openWhatsApp(OrderModel order, String pharmacyName) async {
    final cleanPhone = order.phone.replaceAll(RegExp(r'\D'), '');
    final internationalPhone = cleanPhone.startsWith('0')
        ? '2$cleanPhone' // standard Egyptian country code prefix
        : cleanPhone;

    final orderCode = order.id
        .substring(0, order.id.length > 8 ? 8 : order.id.length)
        .toUpperCase();
    final itemsList = order.items.isNotEmpty
        ? order.items
              .map((i) => '• ${i.medicineName} (x${i.quantity})')
              .join('\n')
        : 'الروشتة المسجلة';

    final text =
        'أهلاً بك يا ${order.customerName}، معكم صيدلية $pharmacyName 🏥\n'
        'بخصوص طلبكم رقم RX-$orderCode:\n'
        '$itemsList\n'
        'إجمالي الحساب: ${order.netTotal.toStringAsFixed(2)} ج.م شامل التوصيل.\n'
        'الطلب حالياً: ${_getStatusArabic(order.status)}.\n'
        'يسعدنا خدمتكم دائماً!';

    final uri = Uri.parse(
      'https://wa.me/$internationalPhone?text=${Uri.encodeComponent(text)}',
    );
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  // Direct Phone Call
  Future<void> makePhoneCall(String phone) async {
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  String _getStatusArabic(OrderStatus status) {
    switch (status) {
      case OrderStatus.newOrder:
        return 'تم استلامه وجاري المراجعة';
      case OrderStatus.confirmed:
        return 'تم تأكيد الطلب';
      case OrderStatus.preparing:
        return 'جاري تجهيز الأدوية';
      case OrderStatus.outForDelivery:
        return 'خرج مع مندوب التوصيل';
      case OrderStatus.delivered:
        return 'تم التسليم بنجاح';
      case OrderStatus.cancelled:
        return 'تم إلغاء الطلب';
    }
  }

  @override
  void dispose() {
    _repo?.removeListener(_onRepository);
    _repo = null;
    super.dispose();
  }
}
