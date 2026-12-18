class PrescriptionModel {
  final String id;
  final String orderId;
  final String storageBucket;
  final String storagePath;
  final String publicUrl;
  final String originalFileName;
  final int fileSizeBytes;
  final String mimeType;
  final DateTime createdAt;

  PrescriptionModel({
    required this.id,
    required this.orderId,
    required this.storageBucket,
    required this.storagePath,
    required this.publicUrl,
    required this.originalFileName,
    required this.fileSizeBytes,
    required this.mimeType,
    required this.createdAt,
  });

  factory PrescriptionModel.fromJson(Map<String, dynamic> json) {
    return PrescriptionModel(
      id: json['id'] ?? '',
      orderId: json['order_id'] ?? '',
      storageBucket: json['storage_bucket'] ?? 'prescriptions',
      storagePath: json['storage_path'] ?? '',
      publicUrl: json['public_url'] ?? '',
      originalFileName: json['original_file_name'] ?? 'prescription.jpg',
      fileSizeBytes: (json['file_size_bytes'] is num)
          ? (json['file_size_bytes'] as num).toInt()
          : 0,
      mimeType: json['mime_type'] ?? 'image/jpeg',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at']) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'order_id': orderId,
      'storage_bucket': storageBucket,
      'storage_path': storagePath,
      'public_url': publicUrl,
      'original_file_name': originalFileName,
      'file_size_bytes': fileSizeBytes,
      'mime_type': mimeType,
      'created_at': createdAt.toIso8601String(),
    };
  }
}
