import 'package:flutter/material.dart';
import '../core/constants.dart';
import 'order_item_model.dart';
import 'prescription_model.dart';

enum OrderStatus {
  newOrder('new'),
  confirmed('confirmed'),
  preparing('preparing'),
  outForDelivery('out_for_delivery'),
  delivered('delivered'),
  cancelled('cancelled');

  final String value;
  const OrderStatus(this.value);

  static OrderStatus fromString(String val) {
    switch (val.toLowerCase()) {
      case 'confirmed':
        return OrderStatus.confirmed;
      case 'preparing':
        return OrderStatus.preparing;
      case 'out_for_delivery':
        return OrderStatus.outForDelivery;
      case 'delivered':
        return OrderStatus.delivered;
      case 'cancelled':
        return OrderStatus.cancelled;
      case 'new':
      default:
        return OrderStatus.newOrder;
    }
  }

  Color get color {
    switch (this) {
      case OrderStatus.newOrder:
        return AppColors.statusNew;
      case OrderStatus.confirmed:
        return AppColors.statusConfirmed;
      case OrderStatus.preparing:
        return AppColors.statusPreparing;
      case OrderStatus.outForDelivery:
        return AppColors.statusDelivery;
      case OrderStatus.delivered:
        return AppColors.statusDelivered;
      case OrderStatus.cancelled:
        return AppColors.statusCancelled;
    }
  }

  IconData get icon {
    switch (this) {
      case OrderStatus.newOrder:
        return Icons.fiber_new_rounded;
      case OrderStatus.confirmed:
        return Icons.verified_rounded;
      case OrderStatus.preparing:
        return Icons.medical_services_rounded;
      case OrderStatus.outForDelivery:
        return Icons.delivery_dining_rounded;
      case OrderStatus.delivered:
        return Icons.check_circle_rounded;
      case OrderStatus.cancelled:
        return Icons.cancel_rounded;
    }
  }
}

class OrderModel {
  final String id;
  final String customerName;
  final String phone;
  final String deliveryAddress;
  final String? notes;
  final OrderStatus status;
  final String whatsappConfirmationUrl;
  final String telegramAlertStatus;
  final DateTime createdAt;
  final DateTime updatedAt;
  final double totalAmount;
  final double deliveryFee;
  final double discount;
  final String? assignedDriver;
  final String? adminNotes;
  final String paymentMethod;
  final String paymentStatus;
  final List<PrescriptionModel> prescriptions;
  final List<OrderItemModel> items;

  OrderModel({
    required this.id,
    required this.customerName,
    required this.phone,
    required this.deliveryAddress,
    this.notes,
    required this.status,
    required this.whatsappConfirmationUrl,
    this.telegramAlertStatus = 'pending',
    required this.createdAt,
    required this.updatedAt,
    this.totalAmount = 0.0,
    this.deliveryFee = 0.0,
    this.discount = 0.0,
    this.assignedDriver,
    this.adminNotes,
    this.paymentMethod = 'cash',
    this.paymentStatus = 'unpaid',
    this.prescriptions = const [],
    this.items = const [],
  });

  double get netTotal {
    final itemsSum = items.fold(0.0, (sum, item) => sum + item.totalPrice);
    final calculated = itemsSum > 0 ? itemsSum : totalAmount;
    return (calculated + deliveryFee - discount).clamp(0.0, double.infinity);
  }

  factory OrderModel.fromJson(
    Map<String, dynamic> json, {
    List<PrescriptionModel> prescriptions = const [],
    List<OrderItemModel> items = const [],
  }) {
    return OrderModel(
      id: json['id'] ?? '',
      customerName: json['customer_name'] ?? 'Unknown Customer',
      phone: json['phone'] ?? '',
      deliveryAddress: json['delivery_address'] ?? '',
      notes: json['notes'],
      status: OrderStatus.fromString(json['status'] ?? 'new'),
      whatsappConfirmationUrl: json['whatsapp_confirmation_url'] ?? '',
      telegramAlertStatus: json['telegram_alert_status'] ?? 'pending',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'])?.toLocal() ?? DateTime.now()
          : DateTime.now(),
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'])?.toLocal() ?? DateTime.now()
          : DateTime.now(),
      totalAmount: (json['total_amount'] is num)
          ? (json['total_amount'] as num).toDouble()
          : 0.0,
      deliveryFee: (json['delivery_fee'] is num)
          ? (json['delivery_fee'] as num).toDouble()
          : 0.0,
      discount: (json['discount'] is num)
          ? (json['discount'] as num).toDouble()
          : 0.0,
      assignedDriver: json['assigned_driver'],
      adminNotes: json['admin_notes'],
      paymentMethod: json['payment_method'] ?? 'cash',
      paymentStatus: json['payment_status'] ?? 'unpaid',
      prescriptions: prescriptions,
      items: items,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'customer_name': customerName,
      'phone': phone,
      'delivery_address': deliveryAddress,
      'notes': notes,
      'status': status.value,
      'whatsapp_confirmation_url': whatsappConfirmationUrl,
      'telegram_alert_status': telegramAlertStatus,
      'total_amount': totalAmount,
      'delivery_fee': deliveryFee,
      'discount': discount,
      'assigned_driver': assignedDriver,
      'admin_notes': adminNotes,
      'payment_method': paymentMethod,
      'payment_status': paymentStatus,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
    };
  }

  OrderModel copyWith({
    String? id,
    String? customerName,
    String? phone,
    String? deliveryAddress,
    String? notes,
    OrderStatus? status,
    String? whatsappConfirmationUrl,
    String? telegramAlertStatus,
    DateTime? createdAt,
    DateTime? updatedAt,
    double? totalAmount,
    double? deliveryFee,
    double? discount,
    String? assignedDriver,
    String? adminNotes,
    String? paymentMethod,
    String? paymentStatus,
    List<PrescriptionModel>? prescriptions,
    List<OrderItemModel>? items,
  }) {
    return OrderModel(
      id: id ?? this.id,
      customerName: customerName ?? this.customerName,
      phone: phone ?? this.phone,
      deliveryAddress: deliveryAddress ?? this.deliveryAddress,
      notes: notes ?? this.notes,
      status: status ?? this.status,
      whatsappConfirmationUrl:
          whatsappConfirmationUrl ?? this.whatsappConfirmationUrl,
      telegramAlertStatus: telegramAlertStatus ?? this.telegramAlertStatus,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      totalAmount: totalAmount ?? this.totalAmount,
      deliveryFee: deliveryFee ?? this.deliveryFee,
      discount: discount ?? this.discount,
      assignedDriver: assignedDriver ?? this.assignedDriver,
      adminNotes: adminNotes ?? this.adminNotes,
      paymentMethod: paymentMethod ?? this.paymentMethod,
      paymentStatus: paymentStatus ?? this.paymentStatus,
      prescriptions: prescriptions ?? this.prescriptions,
      items: items ?? this.items,
    );
  }
}
