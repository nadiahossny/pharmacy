class CustomerModel {
  final String id;
  final String name;
  final String phone;
  final String? address;
  final String? chronicNotes;
  final double creditBalance; // الآجل / ديون العميل
  final int loyaltyPoints;
  final DateTime createdAt;

  CustomerModel({
    required this.id,
    required this.name,
    required this.phone,
    this.address,
    this.chronicNotes,
    this.creditBalance = 0.0,
    this.loyaltyPoints = 0,
    required this.createdAt,
  });

  bool get hasDebt => creditBalance > 0;

  factory CustomerModel.fromJson(Map<String, dynamic> json) {
    return CustomerModel(
      id: json['id'] ?? '',
      name: json['name'] ?? '',
      phone: json['phone'] ?? '',
      address: json['address'],
      chronicNotes: json['chronic_notes'],
      creditBalance: (json['credit_balance'] is num)
          ? (json['credit_balance'] as num).toDouble()
          : 0.0,
      loyaltyPoints: (json['loyalty_points'] is num)
          ? (json['loyalty_points'] as num).toInt()
          : 0,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at']) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'phone': phone,
      'address': address,
      'chronic_notes': chronicNotes,
      'credit_balance': creditBalance,
      'loyalty_points': loyaltyPoints,
      'created_at': createdAt.toIso8601String(),
    };
  }

  CustomerModel copyWith({
    String? id,
    String? name,
    String? phone,
    String? address,
    String? chronicNotes,
    double? creditBalance,
    int? loyaltyPoints,
    DateTime? createdAt,
  }) {
    return CustomerModel(
      id: id ?? this.id,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      address: address ?? this.address,
      chronicNotes: chronicNotes ?? this.chronicNotes,
      creditBalance: creditBalance ?? this.creditBalance,
      loyaltyPoints: loyaltyPoints ?? this.loyaltyPoints,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
