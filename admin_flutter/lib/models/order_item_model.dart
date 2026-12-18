class OrderItemModel {
  final String id;
  final String orderId;
  final String? medicineId;
  final String medicineName;
  final String? dosageForm;
  final int quantity;
  final double unitPrice;
  final double totalPrice;
  final String? instructions;

  OrderItemModel({
    required this.id,
    required this.orderId,
    this.medicineId,
    required this.medicineName,
    this.dosageForm,
    required this.quantity,
    required this.unitPrice,
    required this.totalPrice,
    this.instructions,
  });

  factory OrderItemModel.fromJson(Map<String, dynamic> json) {
    final qty = (json['quantity'] is num)
        ? (json['quantity'] as num).toInt()
        : 1;
    final price = (json['unit_price'] is num)
        ? (json['unit_price'] as num).toDouble()
        : 0.0;
    final total = (json['total_price'] is num)
        ? (json['total_price'] as num).toDouble()
        : (price * qty);

    return OrderItemModel(
      id: json['id'] ?? '',
      orderId: json['order_id'] ?? '',
      medicineId: json['medicine_id'],
      medicineName: json['medicine_name'] ?? 'Medication',
      dosageForm: json['dosage_form'],
      quantity: qty,
      unitPrice: price,
      totalPrice: total,
      instructions: json['instructions'],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'order_id': orderId,
      'medicine_id': medicineId,
      'medicine_name': medicineName,
      'dosage_form': dosageForm,
      'quantity': quantity,
      'unit_price': unitPrice,
      'total_price': totalPrice,
      'instructions': instructions,
    };
  }

  OrderItemModel copyWith({
    String? id,
    String? orderId,
    String? medicineId,
    String? medicineName,
    String? dosageForm,
    int? quantity,
    double? unitPrice,
    double? totalPrice,
    String? instructions,
  }) {
    return OrderItemModel(
      id: id ?? this.id,
      orderId: orderId ?? this.orderId,
      medicineId: medicineId ?? this.medicineId,
      medicineName: medicineName ?? this.medicineName,
      dosageForm: dosageForm ?? this.dosageForm,
      quantity: quantity ?? this.quantity,
      unitPrice: unitPrice ?? this.unitPrice,
      totalPrice: totalPrice ?? this.totalPrice,
      instructions: instructions ?? this.instructions,
    );
  }
}
