import 'package:flutter/material.dart';
import '../core/constants.dart';
import '../data/pharmacy_rules.dart';

class MedicineBatchModel {
  final String id;
  final String medicineId;
  final String batchNumber;
  final DateTime expiryDate;
  final int quantity;

  MedicineBatchModel({
    required this.id,
    required this.medicineId,
    required this.batchNumber,
    required this.expiryDate,
    required this.quantity,
  });

  bool get isExpired {
    final now = DateTime.now();
    return expiryDate.isBefore(DateTime(now.year, now.month, now.day));
  }

  int get daysUntilExpiry => expiryDate.difference(DateTime.now()).inDays;

  bool get isExpiringSoon => !isExpired && daysUntilExpiry <= 90;

  factory MedicineBatchModel.fromJson(Map<String, dynamic> json) {
    return MedicineBatchModel(
      id: json['id'] ?? '',
      medicineId: json['medicine_id'] ?? '',
      batchNumber: json['batch_number'] ?? 'BATCH-001',
      expiryDate: json['expiry_date'] != null
          ? DateTime.tryParse(json['expiry_date']) ?? DateTime.now()
          : DateTime.now().add(const Duration(days: 365)),
      quantity: (json['quantity'] is num)
          ? (json['quantity'] as num).toInt()
          : 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'medicine_id': medicineId,
      'batch_number': batchNumber,
      'expiry_date': expiryDate.toIso8601String().split('T').first,
      'quantity': quantity,
    };
  }
}

class MedicineModel {
  final String id;
  final String name;
  final String? nameAr;
  final String genericName;
  final String category;
  final String dosageForm;
  final String? barcode;
  final String? shelfLocation;
  final double price;
  final double costPrice;
  final int stockQuantity;
  final int minStockAlert;
  final bool requiresPrescription;
  final bool isActive;

  /// Units on hand whose expiry date is unknown (e.g. opening balance from the
  /// PharmaFly stock report). They are counted but cannot be sold until
  /// someone enters the real date from the pack.
  final int undatedQuantity;

  /// Units whose expiry date is before today. These are the only units the
  /// counter is not allowed to sell.
  final int expiredQuantity;
  final int packUnits;
  final int? stripUnits;
  final CostSource costSource;
  final List<MedicineBatchModel> batches;
  final List<String> substituteIds;

  MedicineModel({
    required this.id,
    required this.name,
    this.nameAr,
    required this.genericName,
    this.category = 'General',
    this.dosageForm = 'Tablets',
    this.barcode,
    this.shelfLocation,
    required this.price,
    this.costPrice = 0.0,
    this.stockQuantity = 0,
    this.minStockAlert = 5,
    this.requiresPrescription = false,
    this.isActive = true,
    this.undatedQuantity = 0,
    this.expiredQuantity = 0,
    this.packUnits = 1,
    this.stripUnits,
    this.costSource = CostSource.actual,
    this.batches = const [],
    this.substituteIds = const [],
  });

  bool get isLowStock => stockQuantity > 0 && stockQuantity <= minStockAlert;
  bool get isOutOfStock => stockQuantity <= 0;

  /// Some units on the shelf have no expiry date yet. Shown as a review flag
  /// ("تاريخ صلاحية غير محدد"); it never blocks the sale.
  bool get needsExpiryDate => undatedQuantity > 0;

  /// Nothing sellable and the only recorded stock is confirmed expired.
  bool get isExpiredOnly => stockQuantity <= 0 && expiredQuantity > 0;

  SaleStatus get saleStatus {
    if (!isActive) return SaleStatus.inactive;
    if (isExpiredOnly) return SaleStatus.expiredOnly;
    if (isOutOfStock) return SaleStatus.zeroStock;
    if (isLowStock) return SaleStatus.low;
    return SaleStatus.available;
  }

  /// "5 علب + 2 شريط"
  String get stockLabel =>
      packsLabel(stockQuantity, packUnits: packUnits, stripUnits: stripUnits);

  Color get stockColor {
    if (isExpiredOnly || isOutOfStock) return AppColors.outOfStock;
    if (isLowStock) return AppColors.lowStock;
    return AppColors.inStock;
  }

  String get stockStatusLabel => saleStatus.label;

  String get displayName =>
      (nameAr != null && nameAr!.isNotEmpty) ? '$name ($nameAr)' : name;

  factory MedicineModel.fromJson(
    Map<String, dynamic> json, {
    List<MedicineBatchModel> batches = const [],
    List<String> substituteIds = const [],
  }) {
    return MedicineModel(
      id: json['id'] ?? '',
      name: json['name'] ?? '',
      nameAr: json['name_ar'],
      genericName: json['generic_name'] ?? '',
      category: json['category'] ?? 'General',
      dosageForm: json['dosage_form'] ?? 'Tablets',
      barcode: json['barcode'],
      shelfLocation: json['shelf_location'],
      price: (json['price'] is num) ? (json['price'] as num).toDouble() : 0.0,
      costPrice: (json['cost_price'] is num)
          ? (json['cost_price'] as num).toDouble()
          : 0.0,
      stockQuantity: (json['stock_quantity'] is num)
          ? (json['stock_quantity'] as num).toInt()
          : 0,
      minStockAlert: (json['min_stock_alert'] is num)
          ? (json['min_stock_alert'] as num).toInt()
          : 5,
      requiresPrescription: json['requires_prescription'] ?? false,
      isActive: json['is_active'] ?? true,
      undatedQuantity: (json['undated_quantity'] is num)
          ? (json['undated_quantity'] as num).toInt()
          : 0,
      expiredQuantity: (json['expired_quantity'] is num)
          ? (json['expired_quantity'] as num).toInt()
          : 0,
      packUnits: (json['pack_units'] is num)
          ? (json['pack_units'] as num).toInt()
          : 1,
      stripUnits: (json['strip_units'] as num?)?.toInt(),
      costSource: CostSourceLabel.parse(json['cost_source']),
      batches: batches,
      substituteIds: substituteIds,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'name_ar': nameAr,
      'generic_name': genericName,
      'category': category,
      'dosage_form': dosageForm,
      'barcode': barcode,
      'shelf_location': shelfLocation,
      'price': price,
      'cost_price': costPrice,
      'stock_quantity': stockQuantity,
      'min_stock_alert': minStockAlert,
      'requires_prescription': requiresPrescription,
      'is_active': isActive,
    };
  }

  MedicineModel copyWith({
    String? id,
    String? name,
    String? nameAr,
    String? genericName,
    String? category,
    String? dosageForm,
    String? barcode,
    String? shelfLocation,
    double? price,
    double? costPrice,
    int? stockQuantity,
    int? minStockAlert,
    bool? requiresPrescription,
    bool? isActive,
    int? undatedQuantity,
    int? expiredQuantity,
    List<MedicineBatchModel>? batches,
    List<String>? substituteIds,
  }) {
    return MedicineModel(
      id: id ?? this.id,
      name: name ?? this.name,
      nameAr: nameAr ?? this.nameAr,
      genericName: genericName ?? this.genericName,
      category: category ?? this.category,
      dosageForm: dosageForm ?? this.dosageForm,
      barcode: barcode ?? this.barcode,
      shelfLocation: shelfLocation ?? this.shelfLocation,
      price: price ?? this.price,
      costPrice: costPrice ?? this.costPrice,
      stockQuantity: stockQuantity ?? this.stockQuantity,
      minStockAlert: minStockAlert ?? this.minStockAlert,
      requiresPrescription: requiresPrescription ?? this.requiresPrescription,
      isActive: isActive ?? this.isActive,
      undatedQuantity: undatedQuantity ?? this.undatedQuantity,
      expiredQuantity: expiredQuantity ?? this.expiredQuantity,
      packUnits: packUnits,
      stripUnits: stripUnits,
      costSource: costSource,
      batches: batches ?? this.batches,
      substituteIds: substituteIds ?? this.substituteIds,
    );
  }
}
