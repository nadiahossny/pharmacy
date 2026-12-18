import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../data/pharmacy_repository.dart';
import '../data/pharmacy_rules.dart';
import '../data/pharmafly_importer.dart';
import '../data/ledger.dart';
import '../models/customer_model.dart';
import '../models/medicine_model.dart';
import '../models/order_item_model.dart';
import '../models/order_model.dart';
import 'app_identity.dart';

class SecureSessionStorage extends LocalStorage {
  const SecureSessionStorage();
  static const _storage = ScopedSecureStorage();
  @override
  Future<void> initialize() async {}
  @override
  Future<String?> accessToken() => _storage.read(key: 'supabase-session');
  @override
  Future<bool> hasAccessToken() async => await accessToken() != null;
  @override
  Future<void> persistSession(String value) =>
      _storage.write(key: 'supabase-session', value: value);
  @override
  Future<void> removePersistedSession() =>
      _storage.delete(key: 'supabase-session');
}

class SupabaseService {
  static final instance = SupabaseService._();
  SupabaseService._();
  SupabaseClient? client;
  PharmacyRepository? repository;
  PharmacyRepository? _subscriptionRepository;
  VoidCallback? _orderListener;
  String? _url, _key;
  bool get isInitialized => client != null;
  String? get currentUrl => _url;
  String? get currentAnonKey => _key;

  Future<void> ensureNormalizedClient() async {
    final u = _url, k = _key;
    if (u != null && k != null) {
      final normalized = normalizeUrl(u);
      if (normalized != u || client == null) {
        await initialize(url: normalized, anonKey: k);
      }
    }
  }
  static bool isPublicKey(String value) {
    if (value.startsWith('sb_publishable_')) return true;
    if (value.startsWith('sb_secret_')) return false;
    try {
      final parts = value.split('.');
      if (parts.length != 3) return false;
      final claims =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
              )
              as Map;
      return claims['role'] == 'anon';
    } catch (_) {
      return false;
    }
  }

  static String normalizeUrl(String raw) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return trimmed;
    }
    if ((uri.host == 'supabase.com' || uri.host == 'app.supabase.com') &&
        uri.pathSegments.length >= 3 &&
        uri.pathSegments[0] == 'dashboard' &&
        uri.pathSegments[1] == 'project') {
      final ref = uri.pathSegments[2];
      if (RegExp(r'^[a-z0-9]{15,30}$').hasMatch(ref)) {
        return 'https://$ref.supabase.co';
      }
    }
    if (uri.host.endsWith('.supabase.co')) {
      return 'https://${uri.host}';
    }
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  Future<bool> initialize({
    required String url,
    required String anonKey,
  }) async {
    final normalizedUrl = normalizeUrl(url);
    final trimmedKey = anonKey.trim();
    if (!normalizedUrl.startsWith('https://') || !isPublicKey(trimmedKey)) {
      return false;
    }
    try {
      if (trimmedKey.split('.').length == 3) {
        final claims =
            jsonDecode(
                  utf8.decode(
                    base64Url.decode(
                      base64Url.normalize(trimmedKey.split('.')[1]),
                    ),
                  ),
                )
                as Map;
        if (claims['role'] != 'anon') return false;
      } else if (!trimmedKey.startsWith('sb_publishable_')) {
        return false;
      }
      if (client != null) {
        if (_url == normalizedUrl && _key == trimmedKey) return true;
        try {
          await client?.dispose();
        } catch (_) {}
        try {
          await Supabase.instance.dispose();
        } catch (_) {}
        client = null;
      }
      try {
        await Supabase.initialize(
          url: normalizedUrl,
          publishableKey: trimmedKey,
          authOptions: const FlutterAuthClientOptions(
            localStorage: SecureSessionStorage(),
          ),
        );
        client = Supabase.instance.client;
      } catch (_) {
        client = SupabaseClient(normalizedUrl, trimmedKey);
      }
      _url = normalizedUrl;
      _key = trimmedKey;
      return true;
    } catch (e) {
      debugPrint('Connection configuration failed: ${e.runtimeType}');
      return false;
    }
  }

  Future<bool> testConnection() async {
    if (client?.auth.currentUser == null) return false;
    try {
      await client!.rpc('pharmacy_health');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> listMembers() async {
    final c = client;
    if (c == null || c.auth.currentUser == null) {
      throw StateError('ادخل وانت متصل علشان تدير الموظفين.');
    }
    final res = await c.rpc('pharmacy_list_members');
    return (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<Map<String, dynamic>> upsertMember({
    required String email,
    required String role,
    required bool active,
    String? displayName,
  }) async {
    final c = client;
    if (c == null || c.auth.currentUser == null) {
      throw StateError('ادخل وانت متصل علشان تدير الموظفين.');
    }
    final res = await c.rpc(
      'pharmacy_upsert_member',
      params: {
        'p_email': email.trim(),
        'p_role': role,
        'p_active': active,
        'p_display_name': displayName?.trim(),
      },
    );
    return Map<String, dynamic>.from(res as Map);
  }

  Future<void> uploadAttachment(String id) async {
    final record = await repository!.db.get(id);
    if (record?['bytes'] == null) {
      throw StateError(
        'Original attachment missing. Restore its encrypted backup before synchronization.',
      );
    }
    await client!.storage
        .from('pharmacy_documents')
        .uploadBinary(
          record!['storage_path'] as String,
          base64Decode(record['bytes'] as String),
          fileOptions: FileOptions(
            upsert: true,
            contentType: record['mime_type'] as String,
          ),
        );
  }

  Future<Uint8List> attachmentBytes(String id) async {
    final record = await repository!.db.get(id);
    if (record == null) throw StateError('بيانات المرفق ناقصة.');
    if (record['bytes'] != null) return base64Decode(record['bytes'] as String);
    final bytes = await client!.storage
        .from('pharmacy_documents')
        .download(record['storage_path'] as String);
    final hash = (await Sha256().hash(
      bytes,
    )).bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    if (hash != record['sha256']) {
      throw StateError(
        'بصمة المرفق غير مطابقة. احتفظ بالنسخة الأصلية للمراجعة.',
      );
    }
    await repository!.db.put('attachment', {
      ...record,
      'bytes': base64Encode(bytes),
    });
    return bytes;
  }

  void subscribeToOrders({required VoidCallback onUpdate}) {
    unsubscribe();
    _subscriptionRepository = repository;
    _orderListener = onUpdate;
    _subscriptionRepository?.addListener(onUpdate);
  }

  void unsubscribe() {
    if (_orderListener != null) {
      _subscriptionRepository?.removeListener(_orderListener!);
    }
    _subscriptionRepository = null;
    _orderListener = null;
  }

  Future<List<MedicineModel>> fetchMedicines() async {
    final repo = repository;
    if (repo == null) return [];
    final now = DateTime.now();
    return repo.products
        .where((p) => p.id == 'demo-product' || isValidProductName(p.name))
        .map((p) => medicineFromProduct(p, now))
        .toList();
  }

  static MedicineModel medicineFromProduct(Product p, DateTime now) =>
      MedicineModel.fromJson(
        {
          ...p.data,
          'generic_name': p.data['generic_name'] ?? '',
          'price': p.price / 100,
          'stock_quantity': p.usable(now),
          'undated_quantity': p.undatedUnits,
          'expired_quantity': p.expiredUnits(now),
          'cost_price': p.cost / 100,
          'cost_source': p.costSource.name,
          'min_stock_alert': p.minimum,
        },
        batches: p.batches
            .where((b) => (b['expiry_date'] as String? ?? '').isNotEmpty)
            .map(
              (b) => MedicineBatchModel.fromJson({...b, 'medicine_id': p.id}),
            )
            .toList(),
        substituteIds: (p.data['substitute_ids'] as List? ?? []).cast<String>(),
      );

  static bool isCashPlaceholderName(String? raw) {
    final norm = normalize(raw ?? '');
    if (norm.isEmpty) return true;
    return const {
      'عميل نقدي',
      'عميل نقدى',
      'نقدي',
      'نقدى',
      'عميل',
      'cash',
      '0',
    }.contains(norm);
  }

  Future<CustomerModel> saveCustomer({
    String? id,
    required String name,
    String phone = '',
    String? address,
    String? chronicNotes,
  }) async {
    final repo = repository;
    if (repo == null) throw StateError('سجل دخول الأول.');
    final cleanName = name.trim();
    final cleanPhone = phone.trim();
    if (cleanName.isEmpty) {
      throw ArgumentError('اكتب اسم العميل.');
    }
    final cid = (id != null && id.trim().isNotEmpty)
        ? id.trim()
        : const Uuid().v4();
    final saved = await repo.saveLocalCustomer({
      'id': cid,
      'name': cleanName,
      'phone': cleanPhone,
      if (address != null && address.trim().isNotEmpty)
        'address': address.trim(),
      if (chronicNotes != null && chronicNotes.trim().isNotEmpty)
        'chronic_notes': chronicNotes.trim(),
    });
    return CustomerModel(
      id: cid,
      name: saved['name'] as String? ?? cleanName,
      phone: saved['phone'] as String? ?? cleanPhone,
      address: saved['address'] as String?,
      chronicNotes: saved['chronic_notes'] as String?,
      creditBalance: repo.balance(cid, supplier: false) / 100,
      createdAt:
          DateTime.tryParse('${saved['updated_at'] ?? ''}') ?? DateTime.now(),
    );
  }

  Future<List<OrderModel>> fetchOrders() async {
    final repo = repository;
    if (repo == null) return [];
    final customerNames = <String, String>{};
    for (final c in await repo.db.list('customer')) {
      final id = '${c['id'] ?? ''}'.trim();
      final name = '${c['name'] ?? ''}'.trim();
      if (id.isNotEmpty && !isCashPlaceholderName(name)) {
        customerNames[id] = name;
      }
    }
    for (final d in repo.documents) {
      final id = '${d['party_id'] ?? ''}'.trim();
      final name = '${d['customer_name'] ?? ''}'.trim();
      if (id.isNotEmpty && !isCashPlaceholderName(name)) {
        customerNames.putIfAbsent(id, () => name);
      }
    }
    final indexed = <({int index, OrderModel order})>[];
    var i = 0;
    for (final d in repo.documents) {
      if (d['type'] == 'sale') {
        indexed.add((
          index: i,
          order: orderFromDocument(d, customerNames: customerNames),
        ));
      }
      i++;
    }
    indexed.sort((a, b) {
      final cmp = b.order.createdAt.compareTo(a.order.createdAt);
      return cmp != 0 ? cmp : b.index.compareTo(a.index);
    });
    return [for (final item in indexed) item.order];
  }

  OrderModel orderFromDocument(
    Map<String, dynamic> d, {
    Map<String, String>? customerNames,
  }) {
    final partyId = '${d['party_id'] ?? ''}'.trim();
    var customerName = '${d['customer_name'] ?? ''}'.trim();
    if (partyId.isNotEmpty && isCashPlaceholderName(customerName)) {
      customerName = customerNames?[partyId] ?? partyId;
    }
    if (customerName.isEmpty) {
      customerName = 'عميل نقدي';
    }
    return OrderModel.fromJson(
      {
        'id': d['id'],
        'customer_name': customerName,
        'phone': d['customer_phone'],
        'status': 'delivered',
        'created_at': d['at'],
        'updated_at': d['at'],
        'total_amount': (d['total_minor'] as int) / 100,
        'delivery_fee': (d['delivery_minor'] as int? ?? 0) / 100,
        'discount': (d['discount_minor'] as int? ?? 0) / 100,
        'payment_method': d['method'],
        'payment_status': (d['paid_minor'] as int) >= (d['total_minor'] as int)
            ? 'paid'
            : 'unpaid',
      },
      items: (d['lines'] as List).asMap().entries.map((e) {
        final l = e.value as Map;
        return OrderItemModel(
          id: '${d['id']}-${e.key}',
          orderId: d['id'] as String,
          medicineId: l['product_id'] as String?,
          medicineName: l['manual'] == true
              ? '${l['name']} — يدوي'
              : ((l['unit_size'] as int? ?? 1) <= 1
                    ? '${l['name']}'
                    : '${l['name']} (${l['unit_size']} وحدة)'),
          quantity: l['quantity'] as int,
          unitPrice: (l['unit_price_minor'] as int) / 100,
          totalPrice:
              ((l['net_minor'] as int) +
                  (l['invoice_discount_minor'] as int? ?? 0)) /
              100,
        );
      }).toList(),
    );
  }
  /// [manualMinimum]: true = the typed reorder point is kept as is; false =
  /// back to the automatic one; null (older callers) = leave it untouched.
  Future<bool> saveMedicine(
    MedicineModel medicine, {
    bool? manualMinimum,
  }) async {
    final repo = repository;
    if (repo == null) throw StateError('سجل دخول الأول.');
    final old = await repo.db.get(medicine.id);
    final existingProduct = old == null
        ? null
        : repo.products.where((p) => p.id == medicine.id).firstOrNull;
    final currentUsable = existingProduct == null
        ? 0
        : existingProduct.usable(DateTime.now());
    if (medicine.stockQuantity != currentUsable) {
      throw StateError(
        'الرصيد بيتغير بس من استيراد رصيد، أو فاتورة شراء، أو إضافة بضاعة، أو مرتجع.',
      );
    }
    await repo.saveProduct({
      ...?old,
      ...medicine.toJson(),
      // The model carries the computed reorder point: only store a value
      // the owner actually typed.
      if (manualMinimum == null) ...{
        'min_stock_alert': old?['min_stock_alert'] ?? 5,
        'min_stock_manual': old?['min_stock_manual'],
      } else if (manualMinimum) ...{
        'min_stock_alert': medicine.minStockAlert,
        'min_stock_manual': true,
      } else ...{
        'min_stock_alert': 5,
        'min_stock_manual': false,
      },
      'price_minor': piastres(medicine.price),
      'pack_units': old?['pack_units'] ?? 1,
    });
    return true;
  }

  Future<bool> adjustMedicineStock(String id, int deduction) => Future.error(
    StateError('لازم تعديل المخزون يتم من خلال مستند رسمي (فاتورة أو جرد).'),
  );
  Future<bool> updateOrderStatus(String id, OrderStatus status) => Future.error(
    StateError('الفواتير المؤكدة لا تُعدّل؛ سجّل مرتجع مرتبط بالفاتورة.'),
  );
  Future<bool> updateOrderDetails({
    required String orderId,
    required double totalAmount,
    required double deliveryFee,
    required double discount,
    String? assignedDriver,
    String? adminNotes,
    String? paymentStatus,
    String? paymentMethod,
    List<OrderItemModel>? items,
  }) => Future.error(
    StateError('الفواتير المؤكدة لا تُعدّل؛ سجّل مرتجع مرتبط بالفاتورة.'),
  );
  Future<List<CustomerModel>> fetchCustomers() async {
    final repo = repository;
    if (repo == null) return [];
    final result = <String, CustomerModel>{};
    for (final c in await repo.db.list('customer')) {
      final id = '${c['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final rawName = '${c['name'] ?? ''}'.trim();
      result[id] = CustomerModel(
        id: id,
        name: rawName.isNotEmpty ? rawName : id,
        phone: '${c['phone'] ?? ''}'.trim(),
        address: c['address'] as String?,
        chronicNotes: c['chronic_notes'] as String?,
        creditBalance: repo.balance(id, supplier: false) / 100,
        createdAt:
            DateTime.tryParse('${c['updated_at'] ?? ''}') ?? DateTime.now(),
      );
    }
    for (final d in repo.documents) {
      final type = d['type'];
      if (type == 'sale') {
        final id = '${d['party_id'] ?? ''}'.trim();
        if (id.isEmpty) continue;
        final existing = result[id];
        final docName = '${d['customer_name'] ?? ''}'.trim();
        final resolvedName =
            (existing != null && !isCashPlaceholderName(existing.name))
            ? existing.name
            : (!isCashPlaceholderName(docName)
                  ? docName
                  : (existing?.name ?? id));
        final docPhone = '${d['customer_phone'] ?? ''}'.trim();
        final resolvedPhone = docPhone.isNotEmpty
            ? docPhone
            : (existing?.phone.isNotEmpty == true
                  ? existing!.phone
                  : (RegExp(r'^\d{7,20}$').hasMatch(id) ? id : ''));
        result[id] = CustomerModel(
          id: id,
          name: resolvedName,
          phone: resolvedPhone,
          address: existing?.address,
          chronicNotes: existing?.chronicNotes,
          creditBalance: repo.balance(id, supplier: false) / 100,
          createdAt:
              existing?.createdAt ??
              DateTime.tryParse('${d['at'] ?? ''}') ??
              DateTime.now(),
        );
      } else if (type == 'pharmafly_sale') {
        final rawCode = '${d['customer_id'] ?? ''}'.trim();
        final rawName = '${d['customer_name'] ?? ''}'.trim();
        final hasCode = rawCode.isNotEmpty && rawCode != '0';
        final hasName = !isCashPlaceholderName(rawName);
        if (!hasCode && !hasName) continue;
        final party = '${d['party_id'] ?? ''}'.trim();
        final id = party.isNotEmpty
            ? party
            : PharmaflyImporter.deterministicCustomerId(
                hasCode ? rawCode : 'name:${normalize(rawName)}',
              );
        result.putIfAbsent(
          id,
          () => CustomerModel(
            id: id,
            name: hasName ? rawName : rawCode,
            phone: '',
            creditBalance: repo.balance(id, supplier: false) / 100,
            createdAt:
                DateTime.tryParse('${d['at'] ?? ''}') ?? DateTime.now(),
          ),
        );
      }
    }
    return result.values.toList();
  }
}
