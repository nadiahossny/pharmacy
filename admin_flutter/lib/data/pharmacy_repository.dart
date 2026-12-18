import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../core/session_controller.dart' show userErrorText;
import '../services/smart_invoice_parser.dart';
import 'catalog_search.dart';
import 'purchase_math.dart';
import 'ledger.dart';
import 'local_database.dart';
import 'import_service.dart';
import 'smart_catalog_matcher.dart';

class SmartImportCommitResult {
  final String importId;
  final SmartImportMode mode;
  final int committedItems;
  final int totalUnits;
  final int totalBonus;
  final int totalNetMinor;
  final int newProductsCreated;
  final int pricesUpdated;
  final int nawakesFulfilled;
  final String? purchaseDocumentId;

  const SmartImportCommitResult({
    required this.importId,
    required this.mode,
    required this.committedItems,
    required this.totalUnits,
    required this.totalBonus,
    required this.totalNetMinor,
    required this.newProductsCreated,
    required this.pricesUpdated,
    required this.nawakesFulfilled,
    this.purchaseDocumentId,
  });
}

class PharmacyRepository extends ChangeNotifier {
  final LocalDatabase db;
  final String actorId, deviceId;
  final String actorEmail, actorName;
  final String deviceProof;
  final String pharmacyId;
  final String sourceApp;
  final bool counter, owner;
  final void Function()? authorize;
  final bool Function()? administrativeOnline;
  final DateTime Function() clock;
  PharmacyRepository(
    this.db, {
    required this.actorId,
    required this.deviceId,
    required this.counter,
    required this.owner,
    this.actorEmail = '',
    this.actorName = '',
    this.deviceProof = '',
    this.pharmacyId = 'local',
    this.sourceApp = 'pharmacy',
    this.authorize,
    this.administrativeOnline,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;
  bool busy = false;
  String? error;
  DateTime? lastSync;
  DateTime? counterLastSeen;
  int counterPending = 0;
  List<Product> products = [];

  /// id -> product, rebuilt on every reload. Use instead of scanning
  /// [products] inside list builders (that was O(n²) on large catalogs).
  Map<String, Product> productIndex = {};
  List<Json> documents = [],
      suppliers = [],
      drafts = [],
      imports = [],
      invoiceImports = [],
      supplierOffers = [],
      mirrors = [],
      queue = [];
  List<Json> importReviews = [];
  String get actorLabel => actorName.isNotEmpty
      ? actorName
      : (actorEmail.isNotEmpty ? actorEmail : actorId);
  String uuid() => const Uuid().v4();
  String fulfillmentId(String draftId) =>
      const Uuid().v5(Namespace.url.value, 'fulfillment:$draftId');

  /// [allowOffline] lets the owner queue an administrative change that only
  /// adds data (e.g. a brand-new catalog item with no stock) while the cloud
  /// is unreachable; the server re-verifies owner MFA when it syncs.
  void check({
    bool physical = false,
    bool administrative = false,
    bool allowOffline = false,
  }) {
    authorize?.call();
    if (physical && !counter) {
      throw StateError(
        'البيع وتعديل المخزون بيتعملوا من جهاز متفعّل ككاشير. فعّل الجهاز ده من الإعدادات ← أجهزة الكاشير.',
      );
    }
    if (administrative && !owner) {
      throw StateError('محتاج صلاحية المدير.');
    }
    if (administrative &&
        !allowOffline &&
        administrativeOnline != null &&
        !administrativeOnline!()) {
      throw StateError('اتصل بالإنترنت وأكّد حساب المدير الأول قبل التعديل.');
    }
  }

  Future<void> mergeSnapshot(
    List<Json> records,
    String at, {
    String? cursor,
    Json? access,
  }) => _write(() async {
    check();
    final protected = <String>{};
    for (final row in await db.queue()) {
      if (row['state'] == 'synced') continue;
      for (final c
          in ((row['command'] as Json)['changes'] as List).cast<Json>()) {
        protected.add((c['record'] as Json)['id'] as String);
      }
    }
    for (final record in records) {
      final body = Map<String, dynamic>.from(record['body'] as Map);
      if (record['kind'] == 'attachment') {
        final local = await db.get(body['id'] as String);
        if (local?['sha256'] == body['sha256'] && local?['bytes'] != null) {
          body['bytes'] = local!['bytes'];
        }
      }
      if (!protected.contains(body['id'])) {
        await db.put(record['kind'] as String, body);
      }
    }
    final previous = await db.get('sync-meta') ?? <String, dynamic>{};
    await db.put('meta', {
      ...previous,
      'id': 'sync-meta',
      'at': at,
      'cursor': ?cursor,
      if (access != null) 'counter_last_seen': access['counter_last_seen'],
      if (access != null) 'counter_pending': access['counter_pending'],
    });
  });

  /// Re-reads only what changed since the last reload. Listeners (the
  /// inventory screen rebuilds its 22k-item search index) compare
  /// [products] by identity, so the list is replaced only when a product
  /// really changed: a quiet 30-second sync now costs almost nothing.
  var _loaded = false;
  Future<void> reload() async {
    // A repository's first reload always reads everything, even when the
    // database was shared with an earlier repository.
    final taken = db.takeChanges();
    final changes = _loaded ? taken : null;
    _loaded = true;
    bool changed(String kind) => changes == null || changes.containsKey(kind);
    final productIds = changes?['product'];
    if (changes == null || (productIds != null && productIds.length > 500)) {
      products = (await db.list('product')).map(Product.new).toList();
      productIndex = {for (final p in products) p.id: p};
    } else if (productIds != null) {
      final next = List<Product>.of(products);
      final index = Map<String, Product>.of(productIndex);
      final position = {for (var i = 0; i < next.length; i++) next[i].id: i};
      final removed = <String>{};
      for (final id in productIds) {
        final row = await db.getWithKind(id);
        if (row == null || row.kind != 'product') {
          if (index.remove(id) != null) removed.add(id);
          continue;
        }
        final product = Product(row.record);
        index[id] = product;
        final at = position[id];
        if (at == null) {
          position[id] = next.length;
          next.add(product);
        } else {
          next[at] = product;
        }
      }
      if (removed.isNotEmpty) next.removeWhere((p) => removed.contains(p.id));
      products = next;
      productIndex = index;
    }
    // ~45k imported sales live here: re-read only the changed ones.
    final documentIds = changes?['document'];
    if (changes == null || (documentIds != null && documentIds.length > 500)) {
      documents = await db.list('document');
    } else if (documentIds != null) {
      final next = List<Json>.of(documents);
      final position = {
        for (var i = 0; i < next.length; i++) next[i]['id'] as String: i,
      };
      final removed = <String>{};
      for (final id in documentIds) {
        final row = await db.getWithKind(id);
        if (row == null || row.kind != 'document') {
          if (position.containsKey(id)) removed.add(id);
          continue;
        }
        final at = position[id];
        if (at == null) {
          position[id] = next.length;
          next.add(row.record);
        } else {
          next[at] = row.record;
        }
      }
      if (removed.isNotEmpty) {
        next.removeWhere((d) => removed.contains(d['id']));
      }
      documents = next;
    }
    // Reorder points (Product.minimum) follow about a week of real sales.
    SalesVelocity.rebuild(documents, clock());
    if (changed('supplier')) suppliers = await db.list('supplier');
    if (changed('draft')) drafts = await db.list('draft');
    if (changed('import')) imports = await db.list('import');
    if (changed('invoice_import')) {
      invoiceImports = (await db.list('invoice_import'))
        ..sort((a, b) => ('${b['at'] ?? ''}').compareTo('${a['at'] ?? ''}'));
    }
    if (changed('supplier_offer')) {
      supplierOffers = await db.list('supplier_offer');
    }
    if (changed('mirror')) mirrors = await db.list('mirror');
    queue = await db.queue();
    if (changed('import_review')) {
      importReviews = await db.list('import_review');
    }
    final meta = await db.get('sync-meta');
    lastSync = DateTime.tryParse(meta?['at'] as String? ?? '');
    counterLastSeen = DateTime.tryParse(
      meta?['counter_last_seen'] as String? ?? '',
    );
    counterPending = (meta?['counter_pending'] as num?)?.toInt() ?? 0;
    notifyListeners();
  }

  Future<T> _write<T>(
    Future<T> Function() action, {
    bool reloadAfter = true,
  }) async {
    if (busy) throw StateError('فيه حركة تانية بتتحفظ دلوقتي. استنى ثانية.');
    busy = true;
    error = null;
    notifyListeners();
    try {
      final result = await db.transaction(action);
      if (reloadAfter) await reload();
      return result;
    } catch (e) {
      error = userErrorText(e);
      rethrow;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _commit(
    String operation,
    Json document,
    List<Json> changes,
  ) async {
    final id = document['id'] as String;
    final command = <String, dynamic>{
      'id': id,
      'operation': operation,
      'source_app': sourceApp,
      'actor_id': actorId,
      'device_id': deviceId,
      'device_proof': deviceProof,
      'at': clock().toUtc().toIso8601String(),
      'document': document,
      'changes': changes,
    };
    for (final change in changes) {
      final record = change['record'] as Json;
      if (change['kind'] == 'product') {
        final before = await db.get(record['id'] as String);
        final previous = {
          for (final b in (before?['batches'] as List? ?? []).cast<Json>())
            b['id']: b,
        };
        for (final b in (record['batches'] as List? ?? []).cast<Json>()) {
          final delta =
              (b['quantity'] as int) -
              (previous[b['id']]?['quantity'] as int? ?? 0);
          if (delta != 0) {
            await db.put('movement', {
              'id': uuid(),
              'document_id': id,
              'product_id': record['id'],
              'batch_id': b['id'],
              'quantity_change': delta,
              'at': command['at'],
              'actor_id': actorId,
              'device_id': deviceId,
            });
          }
        }
      }
      await db.put(change['kind'] as String, record);
    }
    await db.put('audit', {
      'id': uuid(),
      'actor_id': actorId,
      'device_id': deviceId,
      'operation': operation,
      'source_app': sourceApp,
      'reference': id,
      'at': command['at'],
    });
    await db.enqueue(command);
    if ([
      'sale',
      'purchase',
      'return',
      'payment',
      'import',
      'reconciliation',
    ].contains(operation)) {
      await db.put('mirror', {
        'id': 'mirror-$id',
        'document_id': id,
        'operation': operation,
        'source_app': sourceApp,
        'at': command['at'],
        'legacy_reference': null,
      });
    }
  }

  Json change(String kind, Json record, [int before = 0]) => {
    'kind': kind,
    'before_version': before,
    'record': record,
  };
  Future<Product> product(String id) async {
    final value = await db.get(id);
    if (value == null) {
      throw StateError('الصنف مش موجود على الجهاز ده. اعمل مزامنة الأول.');
    }
    return Product(value);
  }

  Future<void> saveProduct(Json value) => _write(() async {
    final existing = await db.get(value['id'] as String);
    check(administrative: true, allowOffline: existing == null);
    final p = Product({
      ...value,
      'version': existing?['version'] ?? 0,
      'batches': existing?['batches'] ?? [],
      'aliases': value['aliases'] ?? existing?['aliases'] ?? [],
    });
    if (p.name.trim().isEmpty ||
        p.price < 0 ||
        p.pack <= 0 ||
        (p.data['history_days'] as int? ?? 28) < 1 ||
        (p.data['history_days'] as int? ?? 28) > 365 ||
        ((p.data['strip_units'] as int? ?? 1) <= 0) ||
        [
          p.minimum,
          p.data['target_units'] as int? ?? 0,
          p.data['lead_days'] as int? ?? 0,
          p.data['review_days'] as int? ?? 0,
          p.data['safety_days'] as int? ?? 0,
        ].any((v) => v < 0)) {
      throw ArgumentError(
        'راجع الاسم والسعر ووحدات العلبة وإعدادات إعادة الطلب.',
      );
    }
    final updated = p.changed({
      'created_by': existing?['created_by'] ?? actorLabel,
      'updated_by': actorLabel,
      'updated_at': clock().toUtc().toIso8601String(),
    });
    final strip = p.data['strip_units'] as int?;
    if (strip != null && p.pack % strip != 0) {
      throw ArgumentError('وحدات الشريط لازم تقسم وحدات العلبة من غير باقي.');
    }
    if ((p.data['pack_price_minor'] as int? ?? 0) < 0 ||
        (p.data['strip_price_minor'] as int? ?? 0) < 0) {
      throw ArgumentError('سعر العلبة أو الشريط غير صحيح.');
    }
    // Different products may share one barcode (same item from two
    // companies, or a reused EAN). Scanning then opens a picker instead of
    // guessing, so saving is never blocked here.
    await _commit(
      'catalog',
      {'id': uuid()},
      [change('product', updated.data, p.version)],
    );
  });

  /// Archives (hides) or restores a catalog item. There is no hard delete:
  /// sales, purchases and stock history keep pointing at the item, so it is
  /// only marked inactive and disappears from search, sale and the item list.
  Future<void> setProductActive(String id, bool active) async {
    final existing = await db.get(id);
    if (existing == null) {
      throw StateError('الصنف مش موجود على الجهاز ده. اعمل مزامنة الأول.');
    }
    await saveProduct({
      ...existing,
      'is_active': active,
      'archived_at': active ? null : clock().toUtc().toIso8601String(),
    });
  }

  Future<Json> saveLocalCustomer(Json record) async {
    final id = '${record['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      throw ArgumentError('كود العميل مطلوب.');
    }
    final existing = await db.get(id);
    final saved = <String, dynamic>{
      ...?existing,
      ...record,
      'id': id,
      'name': '${record['name'] ?? existing?['name'] ?? ''}'.trim(),
      'phone': '${record['phone'] ?? existing?['phone'] ?? ''}'.trim(),
      'updated_at': clock().toUtc().toIso8601String(),
    };
    await db.put('customer', saved);
    notifyListeners();
    return saved;
  }

  Future<void> saveSupplier(Json value) => _write(() async {
    check(administrative: true);
    final previous = await db.get(value['id'] as String);
    final version = previous?['version'] as int? ?? 0;
    if ((value['name'] as String? ?? '').trim().isEmpty) {
      throw ArgumentError('لازم تكتب اسم المورد.');
    }
    await _commit(
      'supplier',
      {'id': uuid()},
      [
        change('supplier', {...value, 'version': version + 1}, version),
      ],
    );
  });
  Future<Json> postSale({
    required String id,
    required List<SaleLine> lines,
    required int invoiceDiscount,
    required int paid,
    required String method,
    String? customerId,
    int deliveryFee = 0,
    String? customerName,
    String? customerPhone,
  }) => _write(() async {
    check(physical: true);
    final input = {
      'lines': lines.map((l) => l.toJson()).toList(),
      'discount': invoiceDiscount,
      'paid': paid,
      'method': method,
      'customer_id': customerId,
      'customer_phone': customerPhone,
      'delivery': deliveryFee,
    };
    final previous = await db.get(id);
    if (previous != null) {
      if (previous['type'] != 'sale' ||
          jsonEncode(previous['input']) != jsonEncode(input)) {
        throw StateError(
          'الفاتورة دي اتسجلت قبل كده ببيانات مختلفة. اطبع الفاتورة المحفوظة أو ابدأ فاتورة جديدة.',
        );
      }
      return previous;
    }
    if (lines.isEmpty ||
        deliveryFee < 0 ||
        !['cash', 'card', 'vodafone_cash', 'deferred'].contains(method)) {
      throw ArgumentError('أصناف الفاتورة أو طريقة الدفع غير صحيحة.');
    }
    for (final l in lines) {
      if (l.quantity <= 0 ||
          l.unitSize <= 0 ||
          l.unitPrice < 0 ||
          l.discount < 0 ||
          l.net < 0) {
        throw ArgumentError('الكمية أو الوحدة أو الخصم غير صحيح.');
      }
    }
    final shares = allocate(invoiceDiscount, lines.map((l) => l.net).toList());
    final resultLines = <Json>[], changes = <Json>[];
    final dispensing = <String, Product>{}, originalVersions = <String, int>{};
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.isManual) {
        if (!owner ||
            line.manualName!.trim().isEmpty ||
            (line.manualReason ?? '').trim().isEmpty ||
            line.unitPrice <= 0) {
          throw ArgumentError(
            'البند اليدوي محتاج اسم وسعر أكبر من صفر وسبب وحساب مدير الصيدلية.',
          );
        }
        resultLines.add({
          ...line.toJson(),
          'name': line.manualName!.trim(),
          'allocations': <Json>[],
          'invoice_discount_minor': shares[i],
          'net_minor': line.net - shares[i],
        });
        continue;
      }
      final p = dispensing[line.productId] ?? await product(line.productId);
      originalVersions.putIfAbsent(p.id, () => p.version);
      if (line.unitSize != 1 &&
          line.unitSize != p.pack &&
          line.unitSize != (p.data['strip_units'] as int? ?? 0)) {
        throw ArgumentError('وحدة البيع مش معروفة.');
      }
      if (!owner && line.unitPrice != p.priceFor(line.unitSize)) {
        throw StateError('تغيير السعر محتاج صلاحية المدير.');
      }
      // FEFO: nearest known expiry first, then stock whose expiry is still
      // unknown ("needs review" — sellable). Confirmed-expired is skipped.
      final today = clock().toIso8601String().substring(0, 10);
      final batches = p.batches
        ..sort(
          (a, b) => (a['expiry_date'] as String? ?? '9999').compareTo(
            b['expiry_date'] as String? ?? '9999',
          ),
        );
      var need = line.quantity * line.unitSize;
      final allocations = <Json>[];
      var expiredSkipped = 0;
      for (final batch in batches) {
        final expiry = batch['expiry_date'] as String?;
        if (expiry != null &&
            expiry.isNotEmpty &&
            expiry.compareTo(today) < 0) {
          expiredSkipped += max(0, batch['quantity'] as int? ?? 0);
          continue;
        }
        final take = min(need, max(0, batch['quantity'] as int? ?? 0));
        if (take > 0) {
          batch['quantity'] = (batch['quantity'] as int) - take;
          need -= take;
          allocations.add({
            'batch_id': batch['id'],
            'quantity': take,
            'expiry_date': (expiry == null || expiry.isEmpty) ? null : expiry,
            'cost_minor': batch['cost_minor'],
          });
        }
      }
      if (need > 0 && line.overrideStock) {
        allocations.add({
          'batch_id': unrecordedStockBatch,
          'quantity': need,
          'expiry_date': null,
          'cost_minor': null,
        });
        need = 0;
      }
      if (need != 0) {
        throw StateError(
          expiredSkipped > 0
              ? '${p.name}: الكمية المتاحة منتهية الصلاحية ولا يمكن بيعها. اختر بديلاً.'
              : '${p.name}: الرصيد المسجل لا يكفي. استخدم "بيع على أي حال (تحديث الرصيد)".',
        );
      }
      final updated = p.changed({'batches': batches});
      dispensing[p.id] = updated;
      resultLines.add({
        ...line.toJson(),
        'name': p.name,
        'allocations': allocations,
        'invoice_discount_minor': shares[i],
        'net_minor': line.net - shares[i],
      });
    }
    for (final e in dispensing.entries) {
      changes.add(
        change('product', {
          ...e.value.data,
          'version': originalVersions[e.key]! + 1,
        }, originalVersions[e.key]!),
      );
    }
    final total = resultLines.fold<int>(
      deliveryFee,
      (n, l) => n + (l['net_minor'] as int),
    );
    if (total <= 0) {
      throw ArgumentError(
        'إجمالي الفاتورة لازم يكون أكبر من صفر (مينفعش خصم ١٠٠٪ أو فاتورة بصفر جنيه).',
      );
    }
    if (paid < 0 ||
        paid > total ||
        (paid < total && (customerId == null || customerId.trim().isEmpty))) {
      throw ArgumentError(
        'البيع الآجل أو الدفع الجزئي محتاج تختار حساب عميل، والمدفوع مينفعش يزيد عن الصافي.',
      );
    }
    final cleanCustomerId = customerId == null || customerId.trim().isEmpty
        ? null
        : customerId.trim();
    const cashPlaceholders = {
      'عميل نقدي',
      'عميل نقدى',
      'نقدي',
      'نقدى',
      'cash',
    };
    final rawCustomerName = (customerName ?? '').trim();
    final hasExplicitName =
        rawCustomerName.isNotEmpty &&
        !cashPlaceholders.contains(normalize(rawCustomerName));
    var resolvedCustomerName = hasExplicitName ? rawCustomerName : 'عميل نقدي';
    var resolvedCustomerPhone = customerPhone?.trim();
    if (cleanCustomerId != null) {
      final existingCust = await db.get(cleanCustomerId);
      final savedName = (existingCust?['name'] as String? ?? '').trim();
      final savedPhone = (existingCust?['phone'] as String? ?? '').trim();
      if (!hasExplicitName) {
        resolvedCustomerName = savedName.isNotEmpty
            ? savedName
            : cleanCustomerId;
      }
      if ((resolvedCustomerPhone == null || resolvedCustomerPhone.isEmpty) &&
          savedPhone.isNotEmpty) {
        resolvedCustomerPhone = savedPhone;
      }
      if (existingCust == null ||
          (hasExplicitName && savedName != resolvedCustomerName) ||
          ((resolvedCustomerPhone ?? '').isNotEmpty &&
              savedPhone != resolvedCustomerPhone)) {
        await db.put('customer', {
          ...?existingCust,
          'id': cleanCustomerId,
          'name': resolvedCustomerName,
          'phone': resolvedCustomerPhone ?? '',
          'updated_at': clock().toUtc().toIso8601String(),
        });
      }
    }
    final nowLocal = clock();
    final doc = <String, dynamic>{
      'id': id,
      'type': 'sale',
      'source_app': sourceApp,
      'version': 1,
      'at': nowLocal.toUtc().toIso8601String(),
      'sale_date': nowLocal.toIso8601String().substring(0, 10),
      'sale_time': nowLocal.toIso8601String().substring(11, 16),
      'transaction_type': 'مبيعات',
      'payment_type': method == 'cash' ? 'نقدية' : method,
      'lines': resultLines,
      'total_minor': total,
      'discount_minor': invoiceDiscount,
      'delivery_minor': deliveryFee,
      'paid_minor': paid,
      'remaining_minor': total - paid,
      'method': method,
      'party_id': cleanCustomerId,
      'customer_name': resolvedCustomerName,
      'customer_phone': resolvedCustomerPhone,
      'source': 'POS',
      'warehouse': 'Main',
      'user_role': owner ? 'مدير الصيدلية' : 'كاشير',
      'seller_name': actorLabel,
      'created_by': actorLabel,
      'updated_by': actorLabel,
      'input': input,
    };
    changes.add(change('document', doc));
    await _commit('sale', doc, changes);
    return doc;
  });
  Future<void> receiveStock({
    required String id,
    required String productId,
    required int quantity,
    required int unitSize,
    required String expiry,
    String batchNumber = '',
    int? unitCost,
  }) => _write(() async {
    check(physical: true);
    if (!owner) throw StateError('استلام البضاعة محتاج حساب الصيدلية.');
    final input = {
      'product_id': productId,
      'quantity': quantity,
      'unit_size': unitSize,
      'expiry_date': expiry,
      'batch_number': batchNumber.trim(),
      'unit_cost_minor': unitCost,
    };
    final previous = await db.get(id);
    if (previous != null) {
      if (previous['type'] == 'stock_receipt' &&
          jsonEncode(previous['input']) == jsonEncode(input)) {
        return;
      }
      throw StateError('رقم الاستلام ده اتسجل قبل كده.');
    }
    final p = await product(productId);
    final date = ImportService.date(expiry);
    if (quantity <= 0 ||
        !{
          1,
          p.pack,
          if (p.data['strip_units'] != null) p.data['strip_units'] as int,
        }.contains(unitSize) ||
        date == null ||
        date.compareTo(clock().toIso8601String().substring(0, 10)) < 0 ||
        (unitCost != null && unitCost < 0)) {
      throw ArgumentError('راجع الكمية والوحدة والصلاحية والتكلفة.');
    }
    final batchId = uuid();
    final batch = <String, dynamic>{
      'id': batchId,
      'batch_number': batchNumber.trim().isEmpty
          ? 'RECEIPT-${id.substring(0, 8)}'
          : batchNumber.trim(),
      'quantity': quantity * unitSize,
      'expiry_date': date,
      'cost_minor': unitCost == null ? null : unitCost / unitSize,
      'receipt_id': id,
    };
    final doc = <String, dynamic>{
      'id': id,
      'version': 1,
      'type': 'stock_receipt',
      ...input,
      'batch_id': batchId,
      'batch': batch,
      'at': clock().toUtc().toIso8601String(),
      'source_app': sourceApp,
      'input': input,
    };
    await _commit('stock_receipt', doc, [
      change(
        'product',
        p.changed({
          'batches': [...p.batches, batch],
        }).data,
        p.version,
      ),
      change('document', doc),
    ]);
  });

  Future<void> receivePurchase(Json draft) => _write(() async {
    check(physical: true);
    if (!owner) {
      throw StateError('استلام فواتير المشتريات محتاج صلاحية المدير.');
    }
    final previous = await db.get(draft['id'] as String);
    if (previous != null) {
      if (previous['type'] == 'purchase' &&
          previous['party_id'] == draft['party_id'] &&
          previous['reference'] == draft['reference']) {
        return;
      }
      throw StateError('الفاتورة دي اتسجلت قبل كده.');
    }
    if (await db.get(draft['party_id'] as String? ?? '') == null ||
        (draft['reference'] as String? ?? '').trim().isEmpty) {
      throw ArgumentError('لازم تكتب المورد ورقم الفاتورة.');
    }
    final lines = (draft['lines'] as List).cast<Json>();
    if (lines.isEmpty) throw ArgumentError('الفاتورة لازم يكون فيها أصناف.');
    final changes = <Json>[], posted = <Json>[];
    final receivedProducts = <String, Product>{},
        originalVersions = <String, int>{};
    final amounts = lines
        .map(
          (l) =>
              (l['quantity'] as int) * (l['unit_price_minor'] as int) -
              (l['discount_minor'] as int? ?? 0),
        )
        .toList();
    final discounts = allocate(draft['discount_minor'] as int? ?? 0, amounts);
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final productId = l['product_id'] as String;
      final p = receivedProducts[productId] ?? await product(productId);
      originalVersions.putIfAbsent(productId, () => p.version);
      final quantity = l['quantity'] as int, bonus = l['bonus'] as int? ?? 0;
      final unit = l['unit_size'] as int? ?? 1;
      if (unit != 1 &&
          unit != p.pack &&
          unit != (p.data['strip_units'] as int? ?? 0)) {
        throw ArgumentError('وحدة الشراء مش معروفة.');
      }
      final expiry = DateTime.tryParse(
        ImportService.date(l['expiry_date'] as String? ?? '') ?? '',
      );
      if (quantity <= 0 ||
          bonus < 0 ||
          (l['unit_price_minor'] as int) < 0 ||
          (l['discount_minor'] as int? ?? 0) < 0 ||
          expiry == null ||
          expiry.isBefore(DateTime(clock().year, clock().month, clock().day)) ||
          (l['batch_number'] as String? ?? '').isEmpty) {
        throw ArgumentError('راجع الكميات والتكلفة والتشغيلة والصلاحية.');
      }
      final batchId = uuid(), net = amounts[i] - discounts[i];
      final baseQuantity = quantity * unit + bonus;
      final batches = p.batches
        ..add({
          'id': batchId,
          'batch_number': l['batch_number'],
          'expiry_date': l['expiry_date'],
          'quantity': baseQuantity,
          'cost_minor': net / baseQuantity,
          'purchase_id': draft['id'],
        });
      receivedProducts[productId] = p.changed({'batches': batches});
      posted.add({
        ...l,
        'unit_size': unit,
        'batch_id': batchId,
        'base_quantity': baseQuantity,
        'invoice_discount_minor': discounts[i],
        'net_minor': net,
      });
    }
    for (final e in receivedProducts.entries) {
      changes.add(
        change('product', {
          ...e.value.data,
          'version': originalVersions[e.key]! + 1,
        }, originalVersions[e.key]!),
      );
    }
    final total = posted.fold<int>(0, (n, l) => n + (l['net_minor'] as int));
    final paid = draft['paid_minor'] as int? ?? 0;
    if (paid < 0 || paid > total) {
      throw ArgumentError('المدفوع خارج إجمالي الفاتورة.');
    }
    if ((await db.list('document')).any(
      (d) =>
          d['type'] == 'purchase' &&
          d['voided'] != true &&
          d['party_id'] == draft['party_id'] &&
          d['reference'] == draft['reference'],
    )) {
      throw StateError(
        'فاتورة المورد دي متسجلة قبل كده بنفس الرقم. لو القديمة غلط، الغيها الأول وبعدين دخّلها تاني.',
      );
    }
    final supplierRec = await db.get(draft['party_id'] as String);
    final nowUtc = clock().toUtc().toIso8601String();
    final doc = {
      ...draft,
      'type': 'purchase',
      'version': 1,
      'lines': posted,
      'total_minor': total,
      'paid_minor': paid,
      'invoice_date':
          (draft['invoice_date'] as String?) ??
          clock().toIso8601String().substring(0, 10),
      'operation_type': 'مشتريات',
      'supplier_name':
          (draft['supplier_name'] as String?) ??
          (supplierRec?['name'] as String? ?? ''),
      'printed_total_minor': draft['printed_total_minor'] ?? total,
      'tax_1_pct_minor': draft['tax_1_pct_minor'] ?? 0,
      'created_by': (draft['created_by'] as String?) ?? actorLabel,
      'last_modified_by': actorLabel,
      'updated_by': actorLabel,
      'at': nowUtc,
    };
    changes.add(change('document', doc));
    await _commit('purchase', doc, changes);
  });
  /// Edits a posted purchase invoice: lines may be changed, added or removed.
  /// Totals, stock batches and the supplier balance follow automatically.
  /// Blocked (with an Arabic reason) when a change would go below units
  /// already sold or returned to the supplier, or below money already paid
  /// against the invoice. An empty invoice is never saved: use
  /// [voidPurchase] to cancel the whole invoice.
  Future<void> updatePurchase(String id, Json payload) =>
      _write(() => _editPurchase(id, payload, voiding: false));

  /// Cancels a whole posted purchase invoice: removes its batches and its
  /// amount from the supplier account. Allowed only while nothing from it was
  /// sold or returned and no payment was recorded against it.
  Future<void> voidPurchase(String id, {String reason = ''}) => _write(
    () => _editPurchase(id, {'void_reason': reason}, voiding: true),
  );

  /// Removes a purchase draft that was never received (no stock effect).
  Future<void> discardDraft(Json value) => _write(() async {
    check();
    if (!owner) throw StateError('حذف المسودة محتاج صلاحية المدير.');
    final existing = await db.get(value['id'] as String);
    if (existing == null) return;
    if (existing['received'] == true && existing['discarded'] != true) {
      throw StateError('المسودة دي اتستلمت بالفعل ومينفعش تتحذف.');
    }
    final version = existing['version'] as int? ?? 0;
    await _commit(
      'draft',
      {'id': uuid()},
      [
        change('draft', {
          ...existing,
          'discarded': true,
          'received': true,
          'updated_by': actorLabel,
          'updated_at': clock().toUtc().toIso8601String(),
          'version': version + 1,
        }, version),
      ],
    );
  });

  Future<void> _editPurchase(
    String id,
    Json payload, {
    required bool voiding,
  }) async {
    check(physical: true);
    if (!owner) {
      throw StateError('تعديل فواتير المشتريات محتاج صلاحية المدير.');
    }
    final old = await db.get(id);
    if (old == null || old['type'] != 'purchase') {
      throw StateError('فاتورة الشراء دي مش موجودة.');
    }
    if (old['voided'] == true) {
      throw StateError('الفاتورة دي اتلغت قبل كده.');
    }
    final oldLines = (old['lines'] as List? ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final newLines = voiding
        ? <Json>[]
        : (payload['lines'] as List? ?? const [])
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
    if (!voiding && newLines.isEmpty) {
      throw ArgumentError(
        'مينفعش تحفظ فاتورة فاضية. لو عايز تلغيها استخدم «إلغاء / حذف الفاتورة بالكامل».',
      );
    }
    final partyId = voiding
        ? old['party_id'] as String?
        : payload['party_id'] as String? ?? old['party_id'] as String?;
    final reference = voiding
        ? '${old['reference'] ?? ''}'
        : '${payload['reference'] ?? old['reference'] ?? ''}'.trim();
    if (await db.get(partyId ?? '') == null || reference.isEmpty) {
      throw ArgumentError('لازم تكتب المورد ورقم الفاتورة.');
    }
    final docs = await db.list('document');
    if (docs.any(
      (d) =>
          d['id'] != id &&
          d['type'] == 'purchase' &&
          d['voided'] != true &&
          d['party_id'] == partyId &&
          d['reference'] == reference,
    )) {
      throw StateError('فيه فاتورة تانية لنفس المورد بنفس الرقم.');
    }
    final returns = docs
        .where((d) => d['original_id'] == id && d['type'] == 'supplier_return')
        .toList();
    final returnedMinor = returns.fold<int>(
      0,
      (n, d) => n + (d['total_minor'] as int? ?? 0),
    );
    final paymentsMinor = docs
        .where((d) => d['original_id'] == id && d['type'] == 'supplier_payment')
        .fold<int>(0, (n, d) => n + (d['total_minor'] as int? ?? 0));

    // Lines keep their stock batch through `batch_id`; any other line is new.
    final oldByBatch = {
      for (final l in oldLines)
        if (l['batch_id'] != null) l['batch_id'] as String: l,
    };
    final keptBatchIds = <String>{};
    for (final l in newLines) {
      final b = l['batch_id'] as String?;
      if (b == null) continue;
      final before = oldByBatch[b];
      if (before == null || before['product_id'] != l['product_id']) {
        throw ArgumentError('سطر في الفاتورة مش مطابق للتشغيلة الأصلية.');
      }
      if (!keptBatchIds.add(b)) {
        throw ArgumentError('نفس السطر اتكرر مرتين في الفاتورة.');
      }
    }
    final removed = oldLines
        .where((l) => !keptBatchIds.contains(l['batch_id']))
        .toList();
    if (removed.isNotEmpty && returns.isNotEmpty) {
      throw StateError(
        'الفاتورة دي عليها مرتجع للمورد، فمينفعش تحذف منها أصناف. عدّل الكميات بس.',
      );
    }

    final working = <String, Product>{}, versions = <String, int>{};
    Future<Product> prod(String pid) async {
      final cached = working[pid];
      if (cached != null) return cached;
      final p = await product(pid);
      versions[pid] = p.version;
      return working[pid] = p;
    }

    String unitsText(int units, Product p) {
      final pack = max(1, p.pack);
      if (pack == 1) return '$units علبة';
      final boxes = units ~/ pack, rest = units % pack;
      return [
        if (boxes > 0) '$boxes علبة',
        if (rest > 0) '$rest وحدة',
      ].join(' و ');
    }

    // Units already gone from a batch (sold, returned, counted out).
    int consumedOf(Json line, Product p) {
      final batch = p.batches
          .where((b) => b['id'] == line['batch_id'])
          .firstOrNull;
      final base = line['base_quantity'] as int? ?? 0;
      return max(0, base - (batch?['quantity'] as int? ?? 0));
    }

    // 1. Removed lines: only while nothing from their batch was used.
    for (final l in removed) {
      final pid = l['product_id'] as String;
      final p = await prod(pid);
      final used = consumedOf(l, p);
      if (used > 0) {
        throw StateError(
          voiding
              ? 'مينفعش تلغي الفاتورة: اتباع أو اترجع ${unitsText(used, p)} من «${p.name}» من التشغيلة دي.'
              : 'مينفعش تحذف «${p.name}»: اتباع أو اترجع منه ${unitsText(used, p)} من التشغيلة دي. تقدر تقلل الكمية لحد ${unitsText(used, p)} بس.',
        );
      }
      working[pid] = p.changed({
        'batches': p.batches.where((b) => b['id'] != l['batch_id']).toList(),
      });
    }

    // 2. Kept and new lines.
    final amounts = newLines
        .map(
          (l) =>
              (l['quantity'] as int? ?? 0) * (l['unit_price_minor'] as int? ?? 0) -
              (l['discount_minor'] as int? ?? 0),
        )
        .toList();
    final discountMinor = voiding ? 0 : payload['discount_minor'] as int? ?? 0;
    final discounts = newLines.isEmpty
        ? <int>[]
        : allocate(discountMinor, amounts);
    final today = DateTime(clock().year, clock().month, clock().day);
    final kept = <Json>[], added = <Json>[];
    for (var i = 0; i < newLines.length; i++) {
      final l = newLines[i];
      final pid = l['product_id'] as String;
      final p = await prod(pid);
      final quantity = l['quantity'] as int? ?? 0,
          bonus = l['bonus'] as int? ?? 0,
          unit = l['unit_size'] as int? ?? 1;
      if (unit != 1 &&
          unit != p.pack &&
          unit != (p.data['strip_units'] as int? ?? 0)) {
        throw ArgumentError('وحدة الشراء مش معروفة للصنف «${p.name}».');
      }
      final isNew = l['batch_id'] == null;
      final expiryIso = ImportService.date('${l['expiry_date'] ?? ''}');
      final expiry = DateTime.tryParse(expiryIso ?? '');
      if (quantity <= 0 ||
          bonus < 0 ||
          (l['unit_price_minor'] as int? ?? -1) < 0 ||
          (l['discount_minor'] as int? ?? 0) < 0 ||
          expiry == null ||
          (isNew && expiry.isBefore(today)) ||
          '${l['batch_number'] ?? ''}'.isEmpty) {
        throw ArgumentError(
          'راجع الكمية والتكلفة والتشغيلة والصلاحية للصنف «${p.name}».',
        );
      }
      final net = amounts[i] - discounts[i];
      if (net < 0) {
        throw ArgumentError('صافي الصنف «${p.name}» بالسالب.');
      }
      final baseQuantity = quantity * unit + bonus;
      final batches = p.batches;
      late final String batchId;
      if (isNew) {
        batchId = uuid();
        batches.add({
          'id': batchId,
          'batch_number': l['batch_number'],
          'expiry_date': expiryIso,
          'quantity': baseQuantity,
          'cost_minor': net / baseQuantity,
          'purchase_id': id,
        });
      } else {
        batchId = l['batch_id'] as String;
        final before = oldByBatch[batchId]!;
        final used = consumedOf(before, p);
        if (baseQuantity < used) {
          throw StateError(
            'مينفعش تقلل «${p.name}» لأقل من ${unitsText(used, p)}: الكمية دي اتباعت أو اترجعت بالفعل من التشغيلة.',
          );
        }
        final idx = batches.indexWhere((b) => b['id'] == batchId);
        final updated = <String, dynamic>{
          ...(idx >= 0 ? batches[idx] : <String, dynamic>{'id': batchId}),
          'batch_number': l['batch_number'],
          'expiry_date': expiryIso,
          'quantity': baseQuantity - used,
          'cost_minor': net / baseQuantity,
          'purchase_id': id,
        };
        if (idx >= 0) {
          batches[idx] = updated;
        } else {
          batches.add(updated);
        }
      }
      working[pid] = p.changed({'batches': batches});
      final posted = <String, dynamic>{
        ...l,
        'unit_size': unit,
        'expiry_date': expiryIso,
        'batch_id': batchId,
        'base_quantity': baseQuantity,
        'invoice_discount_minor': discounts[i],
        'net_minor': net,
      };
      (isNew ? added : kept).add(posted);
    }
    // Kept lines stay in their original order so supplier-return line
    // indexes keep pointing at the same items.
    final order = {
      for (var i = 0; i < oldLines.length; i++) oldLines[i]['batch_id']: i,
    };
    kept.sort((a, b) => order[a['batch_id']]!.compareTo(order[b['batch_id']]!));
    final postedLines = [...kept, ...added];
    final total = postedLines.fold<int>(
      0,
      (n, l) => n + (l['net_minor'] as int),
    );
    final paid = voiding ? 0 : payload['paid_minor'] as int? ?? 0;
    if (paid < 0 || paid > total) {
      throw ArgumentError('المدفوع خارج إجمالي الفاتورة.');
    }
    if (voiding && (paymentsMinor > 0 || returnedMinor > 0)) {
      throw StateError(
        'مينفعش تلغي الفاتورة: عليها دفعات أو مرتجع للمورد مسجلين. الغيهم الأول أو عدّل الفاتورة بدل الإلغاء.',
      );
    }
    if (!voiding && total < paid + paymentsMinor + returnedMinor) {
      throw StateError(
        'إجمالي الفاتورة الجديد (${(total / 100).toStringAsFixed(2)} ج.م) أقل من المدفوع والمرتجع عليها (${((paid + paymentsMinor + returnedMinor) / 100).toStringAsFixed(2)} ج.م).',
      );
    }

    final nowUtc = clock().toUtc().toIso8601String();
    final oldVersion = old['version'] as int? ?? 1;
    final header = voiding
        ? <String, dynamic>{}
        : {
            for (final k in [
              'party_id',
              'supplier_name',
              'reference',
              'invoice_number',
              'invoice_date',
              'printed_total_minor',
              'calculated_total_minor',
              'final_override_minor',
              'variance_minor',
              'tax_total_minor',
              'subtotal_minor',
              'line_discount_total_minor',
              'discount_minor',
            ])
              if (payload.containsKey(k)) k: payload[k],
          };
    final doc = <String, dynamic>{
      ...old,
      ...header,
      'reference': reference,
      'party_id': partyId,
      'lines': postedLines,
      'total_minor': total,
      'paid_minor': paid,
      'discount_minor': voiding ? 0 : discountMinor,
      if (voiding) ...{
        'voided': true,
        'voided_lines': oldLines,
        'voided_by': actorLabel,
        'voided_at': nowUtc,
        'void_reason': payload['void_reason'] ?? '',
        'printed_total_minor': 0,
        'tax_total_minor': 0,
      },
      'edit_count': (old['edit_count'] as int? ?? 0) + 1,
      'last_modified_by': actorLabel,
      'updated_by': actorLabel,
      'updated_at': nowUtc,
      'version': oldVersion + 1,
    };
    doc.remove('tax_1_pct_minor');
    final changes = <Json>[
      for (final e in working.entries)
        change('product', {
          ...e.value.data,
          'version': versions[e.key]! + 1,
          'updated_by': actorLabel,
          'updated_at': nowUtc,
        }, versions[e.key]!),
      change('document', doc, oldVersion),
    ];
    await _commit('purchase_edit', {
      'id': uuid(),
      'type': 'purchase_edit',
      'original_id': id,
      'voided': voiding,
      'before_total_minor': old['total_minor'] ?? 0,
      'after_total_minor': total,
      'at': nowUtc,
    }, changes);
  }

  Future<Json> postReturn({
    required String originalId,
    required int lineIndex,
    required int quantity,
    required bool saleable,
    required String reason,
    String? requestId,
  }) => _write(() async {
    check(physical: true);
    if (requestId != null) {
      final previous = await db.get(requestId);
      if (previous != null &&
          previous['original_id'] == originalId &&
          previous['quantity'] == quantity &&
          previous['line_index'] == lineIndex) {
        return previous;
      }
      if (previous != null) throw StateError('المرتجع ده اتسجل قبل كده.');
    }
    if (reason.trim().isEmpty || quantity <= 0) {
      throw ArgumentError('اكتب كمية أكبر من صفر والسبب.');
    }
    final original = await db.get(originalId);
    if (original == null || !['sale', 'purchase'].contains(original['type'])) {
      throw ArgumentError('اختار فاتورة البيع أو الشراء الأصلية.');
    }
    if (original['type'] == 'purchase' && !owner) {
      throw StateError('مرتجع المورد محتاج صلاحية المدير.');
    }
    final line = (original['lines'] as List)[lineIndex] as Json;
    final prior = (await db.list('document'))
        .where(
          (d) => d['original_id'] == originalId && d['line_index'] == lineIndex,
        )
        .fold<int>(0, (n, d) => n + (d['quantity'] as int));
    final base = original['type'] == 'sale'
        ? (line['quantity'] as int) * (line['unit_size'] as int)
        : line['base_quantity'] as int;
    if (quantity + prior > base) {
      throw ArgumentError(
        'المرتجع أكبر من الكمية المتبقية في الفاتورة الأصلية.',
      );
    }
    final refund =
        (line['net_minor'] as int) * (prior + quantity) ~/ base -
        (line['net_minor'] as int) * prior ~/ base;
    final manual = line['manual'] == true;
    if (manual && saleable) {
      throw ArgumentError(
        'الصنف اليدوي مالوش تشغيلة في المخزون. رجّعه كـ «تالف / عزل» من غير ما يتضاف للرصيد.',
      );
    }
    final p = manual ? null : await product(line['product_id'] as String);
    final batches = p?.batches ?? <Json>[];
    final changes = <Json>[];
    if (original['type'] == 'purchase') {
      final batch = batches.singleWhere((b) => b['id'] == line['batch_id']);
      if ((batch['quantity'] as int) < quantity) {
        throw StateError('الكمية في التشغيلة الأصلية مش كفاية.');
      }
      batch['quantity'] = (batch['quantity'] as int) - quantity;
    } else if (saleable) {
      var skip = prior, left = quantity;
      for (final a in (line['allocations'] as List).cast<Json>()) {
        final size = a['quantity'] as int;
        final ignored = min(skip, size);
        skip -= ignored;
        final take = min(left, size - ignored);
        if (take == 0) continue;
        final expiry = a['expiry_date'] as String?;
        if (expiry != null &&
            expiry.isNotEmpty &&
            expiry.compareTo(clock().toIso8601String().substring(0, 10)) < 0) {
          throw StateError('المرتجع المنتهي لازم يتعزل ومايرجعش للبيع.');
        }
        if (a['batch_id'] == unrecordedStockBatch) {
          left -= take;
          continue;
        }
        final batch = batches
            .where((b) => b['id'] == a['batch_id'])
            .firstOrNull;
        if (batch != null) {
          batch['quantity'] = (batch['quantity'] as int) + take;
        }
        left -= take;
      }
    }
    if (original['type'] == 'purchase' || saleable) {
      changes.add(
        change('product', p!.changed({'batches': batches}).data, p.version),
      );
    }
    final doc = <String, dynamic>{
      'id': requestId ?? uuid(),
      'version': 1,
      'type': original['type'] == 'sale'
          ? 'customer_return'
          : 'supplier_return',
      'original_id': originalId,
      'line_index': lineIndex,
      'prior_quantity': prior,
      'quantity': quantity,
      'party_id': original['party_id'],
      'total_minor': refund,
      'paid_minor': 0,
      'saleable': saleable,
      'reason': reason,
      'at': clock().toUtc().toIso8601String(),
    };
    changes.add(change('document', doc));
    await _commit('return', doc, changes);
    return doc;
  });
  Future<void> recordPayment({
    required String partyId,
    required int amount,
    required String type,
    required String reason,
    String? originalId,
  }) => _write(() async {
    check(physical: true);
    if (!owner && type != 'customer_payment') {
      throw StateError('حركة النقدية دي محتاجة صلاحية المدير.');
    }
    if (![
          'supplier_payment',
          'customer_payment',
          'expense',
          'customer_refund',
          'supplier_refund',
        ].contains(type) ||
        amount <= 0 ||
        reason.trim().isEmpty ||
        partyId.trim().isEmpty) {
      throw ArgumentError('راجع بيانات الدفع.');
    }
    if (originalId != null) {
      final original = await db.get(originalId);
      final expected = {
        'supplier_payment': 'purchase',
        'customer_payment': 'sale',
        'customer_refund': 'customer_return',
        'supplier_refund': 'supplier_return',
      }[type];
      if (original == null ||
          original['type'] != expected ||
          (original['party_id'] != null && original['party_id'] != partyId)) {
        throw ArgumentError(
          'تخصيص الدفع مش مطابق للفاتورة أو الحساب الأصلي.',
        );
      }
      final docs = await db.list('document');
      final allocated = docs
          .where((d) => d['original_id'] == originalId && d['type'] == type)
          .fold<int>(0, (n, d) => n + (d['total_minor'] as int));
      final returned = docs
          .where(
            (d) =>
                d['original_id'] == originalId &&
                ['customer_return', 'supplier_return'].contains(d['type']),
          )
          .fold<int>(0, (n, d) => n + (d['total_minor'] as int));
      if (amount >
          (original['total_minor'] as int) -
              (original['paid_minor'] as int? ?? 0) -
              allocated -
              returned) {
        throw ArgumentError('الدفع أو الاسترداد أكبر من المبلغ المتاح.');
      }
    }
    final doc = <String, dynamic>{
      'id': uuid(),
      'type': type,
      'version': 1,
      'party_id': partyId,
      'original_id': originalId,
      'total_minor': amount,
      'reason': reason,
      'at': clock().toUtc().toIso8601String(),
    };
    await _commit('payment', doc, [change('document', doc)]);
  });
  List<Json>? _balDocsSource;
  int _balDocsLen = -1;
  Map<String, int> _supplierBalances = const {};
  Map<String, int> _customerBalances = const {};

  Map<String, int> balancesByParty({required bool supplier}) {
    if (!identical(_balDocsSource, documents) ||
        _balDocsLen != documents.length) {
      final sup = <String, int>{};
      final cust = <String, int>{};
      for (final d in documents) {
        final partyId = d['party_id'] as String?;
        if (partyId == null || partyId.isEmpty) continue;
        final t = d['type'];
        final amount = d['total_minor'] as int? ?? 0;
        if (t == 'purchase') {
          sup[partyId] =
              (sup[partyId] ?? 0) + amount - (d['paid_minor'] as int? ?? 0);
        } else if (t == 'sale') {
          cust[partyId] =
              (cust[partyId] ?? 0) + amount - (d['paid_minor'] as int? ?? 0);
        } else if (t == 'supplier_return' || t == 'supplier_payment') {
          sup[partyId] = (sup[partyId] ?? 0) - amount;
        } else if (t == 'customer_return' || t == 'customer_payment') {
          cust[partyId] = (cust[partyId] ?? 0) - amount;
        } else if (t == 'supplier_refund') {
          sup[partyId] = (sup[partyId] ?? 0) + amount;
        } else if (t == 'customer_refund') {
          cust[partyId] = (cust[partyId] ?? 0) + amount;
        } else if (t == 'opening_balance') {
          final bal = d['balance_minor'] as int? ?? 0;
          if (d['party_type'] == 'supplier') {
            sup[partyId] = (sup[partyId] ?? 0) + bal;
          } else if (d['party_type'] == 'customer') {
            cust[partyId] = (cust[partyId] ?? 0) + bal;
          }
        }
      }
      _balDocsSource = documents;
      _balDocsLen = documents.length;
      _supplierBalances = sup;
      _customerBalances = cust;
    }
    return supplier ? _supplierBalances : _customerBalances;
  }

  int balance(String partyId, {required bool supplier}) =>
      balancesByParty(supplier: supplier)[partyId] ?? 0;

  Future<void> saveSupplierOffers(
    String batchId,
    List<Json> offers, {
    String sourceSummary = '',
  }) => _write(() async {
    check();
    if (offers.length > 2000) {
      throw ArgumentError('الدفعة الواحدة فيها 2,000 عرض بالكتير.');
    }
    final changes = <Json>[];
    final seen = <String>{};
    for (final offer in offers) {
      final supplier = '${offer['supplier_name'] ?? ''}'.trim();
      final name = '${offer['drug_name'] ?? ''}'.trim();
      final id = const Uuid().v5(
        Namespace.url.value,
        '$batchId|$supplier|${normalize(name)}',
      );
      if (!seen.add(id) || await db.get(id) != null) continue;
      final rec = <String, dynamic>{
        ...offer,
        'id': id,
        'batch_id': batchId,
        'version': 1,
        'normalized_name': normalize('${offer['normalized_name'] ?? name}'),
        'recorded_at': clock().toUtc().toIso8601String(),
        'recorded_by': actorLabel,
      };
      changes.add(change('supplier_offer', rec));
    }
    if (changes.isEmpty) return;
    final batchUuid = Uuid.isValidUUID(fromString: batchId) ? batchId : uuid();
    await _commit('supplier_offers', {
      'id': batchUuid,
      'source_summary': sourceSummary,
      'count': changes.length,
    }, changes);
  });

  Future<void> saveDraft(Json value) => _write(() async {
    if (value['type'] == 'shortage_request') {
      check();
    } else {
      check(administrative: true);
    }
    if (value['type'] == 'shortage_request') {
      final quantity = value['requested'];
      if (value['name'] is! String ||
          (value['name'] as String).trim().isEmpty ||
          quantity is! num ||
          !quantity.isFinite ||
          quantity < 0) {
        throw ArgumentError('طلب الناقص محتاج اسم الصنف وكمية صحيحة.');
      }
    }
    if (value['type'] == 'adjustment_request') {
      final counted = value['counted_quantity'];
      if ('${value['product_id'] ?? ''}'.trim().isEmpty ||
          '${value['batch_id'] ?? ''}'.trim().isEmpty ||
          counted is! int ||
          counted < 0 ||
          '${value['reason'] ?? ''}'.trim().isEmpty) {
        throw ArgumentError('طلب تسوية الجرد محتاج تشغيلة وعدد غير سالب والسبب.');
      }
    }
    if (value['type'] == 'purchase') {
      final lines = (value['lines'] as List? ?? []).cast<Json>();
      if ((value['reference'] as String? ?? '').trim().isEmpty ||
          value['party_id'] == null ||
          lines.isEmpty ||
          lines.any(
            (l) =>
                (l['quantity'] as int? ?? 0) <= 0 ||
                (l['bonus'] as int? ?? 0) < 0 ||
                (l['unit_price_minor'] as int? ?? 0) < 0 ||
                (l['discount_minor'] as int? ?? 0) < 0,
          )) {
        throw ArgumentError(
          'مسودة المشتريات محتاجة مورد ورقم فاتورة وأصناف بكميات وأسعار صحيحة.',
        );
      }
    }
    final existing = await db.get(value['id'] as String),
        version = existing?['version'] as int? ?? 0;
    final nowUtc = clock().toUtc().toIso8601String();
    await _commit(
      'draft',
      {'id': uuid()},
      [
        change('draft', {
          ...value,
          'created_by': existing?['created_by'] ?? actorLabel,
          'updated_by': actorLabel,
          'updated_at': nowUtc,
          'version': version + 1,
        }, version),
      ],
    );
  });

  Future<void> importPharmaflyBatch(
    List<Json> changes, {
    required String importType,
    required String fileName,
    bool reloadAfter = true,
  }) => _write(reloadAfter: reloadAfter, () async {
    check(physical: true, administrative: true);
    if (changes.isEmpty) return;
    final doc = <String, dynamic>{
      'id': uuid(),
      'import_type': importType,
      'file_name': fileName,
      'count': changes.length,
    };
    await _commit('pharmafly_import', doc, changes);
  });

  /// Commits a verified Smart Nawakes or Vendor Restock Invoice batch atomically
  /// to the local encrypted Drift ledger and queues it in the outbox for Supabase sync.
  Future<SmartImportCommitResult> commitSmartImport({
    String? id,
    required SmartImportMode mode,
    required String fileName,
    required SourceDocumentKind sourceKind,
    required String vendorName,
    String invoiceReference = '',
    int paidMinor = 0,
    required List<SmartReviewRow> rows,
    String? invoiceDate,
  }) => _write(() async {
    final importId = id ?? uuid();
    final nowLocal = clock();
    final nowUtc = nowLocal.toUtc().toIso8601String();
    final cleanVendor = vendorName.trim();

    if (rows.isEmpty) {
      throw ArgumentError('وافق على صف واحد على الأقل قبل الحفظ.');
    }

    final createsCatalog = rows.any(
      (r) => r.matchedProduct == null && r.autoCreateNewProduct,
    );

    if (mode == SmartImportMode.vendorInvoice) {
      check(physical: true);
      if (!owner) {
        throw StateError('استلام فواتير المشتريات محتاج صلاحية المدير.');
      }
    } else {
      if (createsCatalog) {
        if (!owner) {
          throw StateError('إنشاء أصناف جديدة في الدليل محتاج صلاحية المدير.');
        }
        check();
      } else {
        check();
      }
    }

    for (final r in rows) {
      if (!r.isReadyToCommit(mode, nowLocal)) {
        throw ArgumentError(
          'Row #${r.source.sourceRowNumber} (${r.source.itemName}) requires review before commit.',
        );
      }
    }

    final changes = <Json>[];
    final workingProducts = <String, Product>{};
    final originalProductVersions = <String, int>{};
    var newProductsCreated = 0;
    var pricesUpdated = 0;
    var nawakesFulfilled = 0;

    Future<Product> ensureRowProduct(SmartReviewRow r) async {
      if (r.matchedProduct != null) {
        final existingId = r.matchedProduct!.id;
        if (workingProducts.containsKey(existingId)) {
          return workingProducts[existingId]!;
        }
        final fresh = await product(existingId);
        originalProductVersions.putIfAbsent(existingId, () => fresh.version);
        workingProducts[existingId] = fresh;
        return fresh;
      }

      // Auto-create new catalog item (Blue row toggled ON)
      final packUnits = SmartCatalogMatcher.inferPackUnitsFromName(
        r.source.itemName,
      );
      final pubEgp = r.publicPrice ?? r.netUnitCost ?? 0.0;
      if (mode == SmartImportMode.vendorInvoice && pubEgp <= 0) {
        throw ArgumentError(
          'Enter a valid Public Price for new item "${r.source.itemName}".',
        );
      }
      final packMinor = max(0, (pubEgp * 100.0).round());
      final unitMinor = packUnits > 1
          ? (packMinor / packUnits).round()
          : packMinor;
      final newId = uuid();
      final rowVendor = r.preferredVendor.trim().isNotEmpty
          ? r.preferredVendor.trim()
          : cleanVendor;
      final newProdData = <String, dynamic>{
        'id': newId,
        'version': 1,
        'name': r.source.itemName.trim(),
        'source_id': r.source.code.trim().isNotEmpty
            ? r.source.code.trim()
            : newId.substring(0, 8),
        'barcode': r.source.code.trim().length >= 8 ? r.source.code.trim() : '',
        'pack_units': packUnits,
        'price_minor': unitMinor,
        'pack_price_minor': packMinor,
        'primary_vendor': rowVendor,
        'last_supplier': rowVendor,
        'discount_pct': r.discountPct ?? 0.0,
        'category': 'General',
        'min_stock_alert': 5,
        'warehouse': 'Main',
        'aliases': <String>[r.source.itemName.trim()],
        'batches': <Json>[],
        'created_by': actorLabel,
        'updated_by': actorLabel,
        'updated_at': nowUtc,
      };
      final created = Product(newProdData);
      originalProductVersions[newId] = 0;
      workingProducts[newId] = created;
      newProductsCreated++;
      return created;
    }

    var totalUnits = 0;
    var totalBonus = 0;
    var totalNetMinor = 0;
    var priceChangeAlerts = 0;
    var shortDatedAlerts = 0;
    String? purchaseDocId;

    if (mode == SmartImportMode.nawakes) {
      // Map existing open shortage_request drafts for clean upsert
      final existingDrafts = (await db.list('draft'))
          .where(
            (d) => d['type'] == 'shortage_request' && d['fulfilled'] != true,
          )
          .toList();
      final stagedDrafts = <String, (Json record, int beforeVersion)>{};

      for (final r in rows) {
        if (r.hasPriceChange) priceChangeAlerts++;
        if (r.isShortDatedAt(nowLocal)) shortDatedAlerts++;

        Product? prod;
        if (r.matchedProduct != null || r.autoCreateNewProduct) {
          prod = await ensureRowProduct(r);
        }

        final reqQty = double.parse(r.quantity.toStringAsFixed(2));
        totalUnits += reqQty.ceil();
        totalBonus += r.bonus;
        if (r.lineNetTotalEgp > 0) {
          totalNetMinor += (r.lineNetTotalEgp * 100.0).round();
        }

        final targetVendor = r.preferredVendor.trim().isNotEmpty
            ? r.preferredVendor.trim()
            : (prod?.primaryVendor.isNotEmpty == true
                  ? prod!.primaryVendor
                  : cleanVendor);
        final targetCode = prod?.sourceCode ?? r.source.code.trim();
        final targetName = prod?.name ?? r.source.itemName.trim();
        final normTarget = searchText(targetName);

        Json? matchDraft;
        for (final d in existingDrafts) {
          if (prod != null &&
              (d['product_id'] == prod.id ||
                  (targetCode.isNotEmpty && d['code'] == targetCode))) {
            matchDraft = d;
            break;
          }
          if (searchText('${d['name'] ?? ''}') == normTarget) {
            matchDraft = d;
            break;
          }
        }

        final draftId = (matchDraft?['id'] as String?) ?? uuid();
        final prevEntry = stagedDrafts[draftId];
        final beforeVer =
            prevEntry?.$2 ?? (matchDraft?['version'] as int? ?? 0);
        final draftRec = <String, dynamic>{
          ...?matchDraft,
          ...?prevEntry?.$1,
          'id': draftId,
          'type': 'shortage_request',
          if (prod != null) 'product_id': prod.id,
          'code': targetCode,
          'name': targetName,
          'requested': reqQty,
          'supplier': targetVendor,
          if (r.publicPrice != null && r.publicPrice! > 0)
            'price': r.publicPrice,
          'fulfilled': false,
          'source_import_id': importId,
          'created_by': matchDraft?['created_by'] ?? actorLabel,
          'updated_by': actorLabel,
          'updated_at': nowUtc,
          'version': beforeVer + 1,
        };
        stagedDrafts[draftId] = (draftRec, beforeVer);
      }

      for (final pEntry in workingProducts.entries) {
        final origVer = originalProductVersions[pEntry.key]!;
        if (origVer == 0) {
          changes.add(
            change('product', {...pEntry.value.data, 'version': 1}, 0),
          );
        }
      }
      for (final dEntry in stagedDrafts.values) {
        changes.add(change('draft', dEntry.$1, dEntry.$2));
      }
    } else {
      // Vendor Restock / Purchase Invoice Mode
      final effectiveVendor = cleanVendor.isNotEmpty
          ? cleanVendor
          : (rows
                    .map((r) => r.preferredVendor.trim())
                    .firstWhere((v) => v.isNotEmpty, orElse: () => '')
                    .isNotEmpty
                ? rows
                      .map((r) => r.preferredVendor.trim())
                      .firstWhere((v) => v.isNotEmpty)
                : 'مخزن أدوية');

      // Find or create supplier entity
      final normVendor = searchText(effectiveVendor);
      Json? supplierRec;
      for (final s in await db.list('supplier')) {
        if (searchText('${s['name'] ?? ''}') == normVendor) {
          supplierRec = s;
          break;
        }
      }
      late final String partyId;
      if (supplierRec != null) {
        partyId = supplierRec['id'] as String;
      } else {
        partyId = uuid();
        changes.add(
          change('supplier', {
            'id': partyId,
            'version': 1,
            'name': effectiveVendor,
            'phone': '',
            'representative': '',
          }, 0),
        );
      }

      final datePart = nowLocal.toIso8601String().substring(0, 10);
      final effectiveRef = invoiceReference.trim().isNotEmpty
          ? invoiceReference.trim()
          : 'IMP-${datePart.replaceAll('-', '')}-${importId.substring(0, 6).toUpperCase()}';

      if ((await db.list('document')).any(
        (d) =>
            d['type'] == 'purchase' &&
            d['voided'] != true &&
            d['party_id'] == partyId &&
            d['reference'] == effectiveRef,
      )) {
        throw StateError(
          'فاتورة المورد رقم «$effectiveRef» متسجلة قبل كده. لو القديمة غلط، الغيها الأول وبعدين دخّلها تاني.',
        );
      }

      purchaseDocId = uuid();
      final postedLines = <Json>[];
      final fulfilledProductIds = <String>{};
      final fulfilledCodes = <String>{};
      final fulfilledNormNames = <String>{};

      for (final r in rows) {
        if (r.hasPriceChange) priceChangeAlerts++;
        if (r.isShortDatedAt(nowLocal)) shortDatedAlerts++;

        final p = await ensureRowProduct(r);
        final pack = p.pack;
        final qtyPacks = max(1, r.quantity.round());
        final bonusPacks = max(0, r.bonus);
        final bonusBaseUnits = bonusPacks * pack;
        final baseQuantity = qtyPacks * pack + bonusBaseUnits;

        final netPackEgp = r.netUnitCost ?? r.publicPrice ?? 0.0;
        final unitPriceMinor = max(0, (netPackEgp * 100.0).round());
        final lineNetMinor = qtyPacks * unitPriceMinor;

        final isoExpiry = r.normalizedIsoExpiry!;
        final batchNo = r.batchNumber.trim().isNotEmpty
            ? r.batchNumber.trim()
            : 'IMP-${effectiveRef.replaceAll(' ', '')}-${r.index + 1}';
        final batchId = uuid();

        final updatedBatches = [
          ...p.batches,
          {
            'id': batchId,
            'batch_number': batchNo,
            'expiry_date': isoExpiry,
            'quantity': baseQuantity,
            'cost_minor': lineNetMinor / baseQuantity,
            'purchase_id': purchaseDocId,
          },
        ];

        final patch = <String, dynamic>{
          'batches': updatedBatches,
          'last_supplier': effectiveVendor,
          if (r.discountPct != null) 'discount_pct': r.discountPct,
          'updated_by': actorLabel,
          'updated_at': nowUtc,
        };

        // Preserve extracted invoice alias for future 100% auto-matching
        final aliases = <String>{
          ...(p.data['aliases'] as List? ?? const []).map((e) => '$e'),
          r.source.itemName.trim(),
        }..removeWhere((s) => s.isEmpty);
        patch['aliases'] = aliases.toList();

        // Update catalog Public Price if flagged & toggled ON by pharmacist
        if (r.hasPriceChange && r.updateCatalogPrice && r.publicPrice != null) {
          final newPackPriceMinor = max(0, (r.publicPrice! * 100.0).round());
          final newUnitMinor = pack > 1
              ? (newPackPriceMinor / pack).round()
              : newPackPriceMinor;
          patch['pack_price_minor'] = newPackPriceMinor;
          patch['price_minor'] = newUnitMinor;
          final stripUnits = p.data['strip_units'] as int?;
          if (stripUnits != null && stripUnits > 0 && pack > 0) {
            patch['strip_price_minor'] =
                ((newPackPriceMinor * stripUnits) / pack).round();
          }
          pricesUpdated++;
        }

        workingProducts[p.id] = Product({...p.data, ...patch});

        postedLines.add({
          'product_id': p.id,
          'name': p.name,
          'quantity': qtyPacks,
          'unit_size': pack,
          'bonus': bonusBaseUnits,
          'unit_price_minor': unitPriceMinor,
          'discount_minor': 0,
          'invoice_discount_minor': 0,
          'net_minor': lineNetMinor,
          'batch_id': batchId,
          'batch_number': batchNo,
          'expiry_date': isoExpiry,
          'base_quantity': baseQuantity,
          if (r.discountPct != null) 'discount_pct': r.discountPct,
          'extra_discount_pct': r.extraDiscountPct,
          'tax_pct': r.taxPct,
          'tax_minor': PurchaseMath.taxInside(lineNetMinor, r.taxPct),
          'effective_pack_cost_egp': double.parse(
            r.effectiveUnitCost.toStringAsFixed(4),
          ),
        });

        totalUnits += qtyPacks;
        totalBonus += bonusPacks;
        totalNetMinor += lineNetMinor;

        fulfilledProductIds.add(p.id);
        if (p.sourceCode.isNotEmpty) fulfilledCodes.add(p.sourceCode);
        if (p.barcode.isNotEmpty) fulfilledCodes.add(p.barcode);
        fulfilledNormNames.add(searchText(p.name));
        fulfilledNormNames.add(searchText(r.source.itemName));
      }

      if (paidMinor < 0 || paidMinor > totalNetMinor) {
        throw ArgumentError('المدفوع مينفعش يكون أكبر من صافي الفاتورة.');
      }

      for (final pEntry in workingProducts.entries) {
        final origVer = originalProductVersions[pEntry.key]!;
        changes.add(
          change('product', {
            ...pEntry.value.data,
            'version': origVer + 1,
          }, origVer),
        );
      }

      // Auto-clear / mark matching items in Nawakes (`shortage_request` drafts) as fulfilled
      for (final d in await db.list('draft')) {
        if (d['type'] != 'shortage_request' || d['fulfilled'] == true) continue;
        final dProdId = '${d['product_id'] ?? ''}';
        final dCode = '${d['code'] ?? ''}'.trim();
        final dNormName = searchText('${d['name'] ?? ''}');
        final matched =
            (dProdId.isNotEmpty && fulfilledProductIds.contains(dProdId)) ||
            (dCode.isNotEmpty && fulfilledCodes.contains(dCode)) ||
            (dNormName.isNotEmpty && fulfilledNormNames.contains(dNormName));
        if (matched) {
          final beforeVer = d['version'] as int? ?? 0;
          changes.add(
            change('draft', {
              ...d,
              'requested': 0,
              'fulfilled': true,
              'fulfilled_at': nowUtc,
              'fulfilled_by_import_id': importId,
              'updated_by': actorLabel,
              'updated_at': nowUtc,
              'version': beforeVer + 1,
            }, beforeVer),
          );
          nawakesFulfilled++;
        }
      }

      final purchaseDoc = <String, dynamic>{
        'id': purchaseDocId,
        'type': 'purchase',
        'version': 1,
        'party_id': partyId,
        'supplier_name': effectiveVendor,
        'reference': effectiveRef,
        'invoice_date': invoiceDate ?? datePart,
        'operation_type': 'مشتريات',
        'lines': postedLines,
        'discount_minor': 0,
        'total_minor': totalNetMinor,
        'printed_total_minor': totalNetMinor,
        'paid_minor': paidMinor,
        'tax_total_minor': postedLines.fold<int>(
          0,
          (n, l) => n + (l['tax_minor'] as int? ?? 0),
        ),
        'source_import_id': importId,
        'created_by': actorLabel,
        'last_modified_by': actorLabel,
        'updated_by': actorLabel,
        'at': nowUtc,
      };
      changes.add(change('document', purchaseDoc, 0));
    }

    final importRecord = <String, dynamic>{
      'id': importId,
      'version': 1,
      'import_mode': mode == SmartImportMode.nawakes
          ? 'nawakes'
          : 'vendor_invoice',
      'vendor_name': cleanVendor,
      'invoice_reference': invoiceReference.trim(),
      'file_name': fileName,
      'source_kind': sourceKind == SourceDocumentKind.image
          ? 'image'
          : 'spreadsheet',
      'imported_by': actorId,
      'imported_by_label': actorLabel,
      'total_items': rows.length,
      'total_units': totalUnits,
      'total_bonus': totalBonus,
      'total_net_minor': totalNetMinor,
      'price_change_count': priceChangeAlerts,
      'short_dated_count': shortDatedAlerts,
      'new_items_created': newProductsCreated,
      'nawakes_fulfilled': nawakesFulfilled,
      'purchase_document_id': ?purchaseDocId,
      'at': nowUtc,
      'summary': {'prices_updated': pricesUpdated, 'paid_minor': paidMinor},
    };
    changes.add(change('invoice_import', importRecord, 0));

    await _commit('smart_invoice_import', importRecord, changes);

    return SmartImportCommitResult(
      importId: importId,
      mode: mode,
      committedItems: rows.length,
      totalUnits: totalUnits,
      totalBonus: totalBonus,
      totalNetMinor: totalNetMinor,
      newProductsCreated: newProductsCreated,
      pricesUpdated: pricesUpdated,
      nawakesFulfilled: nawakesFulfilled,
      purchaseDocumentId: purchaseDocId,
    );
  });
  Future<void> markDraftReceived(Json value) => _write(() async {
    check(physical: true);
    if (!owner) throw StateError('محتاج صلاحية المدير.');
    final existing = await db.get(value['id'] as String);
    if (existing == null) throw StateError('المسودة مش موجودة.');
    final version = existing['version'] as int;
    await _commit(
      'draft',
      {'id': uuid()},
      [
        change('draft', {
          ...existing,
          'received': true,
          'version': version + 1,
        }, version),
      ],
    );
  });
  Future<void> verifyBatch(
    String productId,
    String batchId,
    String expiry,
    num? cost,
    String reason,
  ) => _write(() async {
    check(physical: true, administrative: true);
    ImportService.date(expiry);
    if (expiry.isEmpty ||
        reason.trim().isEmpty ||
        cost != null && (!cost.isFinite || cost < 0)) {
      throw ArgumentError(
        'Expiry, nonnegative cost and verification reason required.',
      );
    }
    final p = await product(productId), batches = p.batches;
    final batch = batches.singleWhere((b) => b['id'] == batchId);
    if ((batch['expiry_date'] as String? ?? '').trim().isNotEmpty) {
      throw StateError(
        'التشغيلة دي متسجل لها صلاحية بالفعل. استخدم تسوية الجرد لو فيه خطأ.',
      );
    }
    batch['expiry_date'] = expiry;
    if (cost != null) batch['cost_minor'] = cost;
    final doc = <String, dynamic>{
      'id': uuid(),
      'version': 1,
      'type': 'batch_verification',
      'product_id': productId,
      'batch_id': batchId,
      'expiry_date': expiry,
      'cost_minor': cost,
      'reason': reason,
      'at': clock().toUtc().toIso8601String(),
    };
    await _commit('verify_batch', doc, [
      change('product', p.changed({'batches': batches}).data, p.version),
      change('document', doc),
    ]);
  });
  Future<void> countStock(
    String productId,
    String batchId,
    int counted,
    String reason, {
    String? requestId,
  }) => _write(() async {
    check(physical: true, administrative: true);
    if (requestId != null) {
      final previous = await db.get(requestId);
      if (previous != null &&
          previous['product_id'] == productId &&
          previous['batch_id'] == batchId &&
          previous['counted_quantity'] == counted) {
        return;
      }
      if (previous != null) {
        throw StateError('التسوية دي اتسجلت قبل كده.');
      }
    }
    if (counted < 0 || reason.trim().isEmpty) {
      throw ArgumentError('اكتب العدد الفعلي (مش سالب) والسبب.');
    }
    final p = await product(productId), batches = p.batches;
    final batch = batches.singleWhere((b) => b['id'] == batchId),
        before = batch['quantity'] as int;
    batch['quantity'] = counted;
    final doc = <String, dynamic>{
      'id': requestId ?? uuid(),
      'version': 1,
      'type': 'stock_adjustment',
      'product_id': productId,
      'batch_id': batchId,
      'before_quantity': before,
      'counted_quantity': counted,
      'reason': reason,
      'at': clock().toUtc().toIso8601String(),
    };
    await _commit('adjustment', doc, [
      change('product', p.changed({'batches': batches}).data, p.version),
      change('document', doc),
    ]);
  });
  int cashNet(Iterable<Json> records) {
    var result = 0;
    for (final d in records) {
      final type = d['type'];
      if (type == 'sale' && d['method'] == 'cash') {
        result += d['paid_minor'] as int? ?? 0;
      }
      if (type == 'purchase') result -= d['paid_minor'] as int? ?? 0;
      if (['customer_payment', 'supplier_refund'].contains(type)) {
        result += d['total_minor'] as int;
      }
      if (['supplier_payment', 'customer_refund', 'expense'].contains(type)) {
        result -= d['total_minor'] as int;
      }
      // A walk-in customer (no account) is always refunded in cash at the
      // counter; an account customer's return lowers their balance instead.
      if (type == 'customer_return' &&
          '${d['party_id'] ?? ''}'.trim().isEmpty) {
        result -= d['total_minor'] as int? ?? 0;
      }
    }
    return result;
  }

  Future<void> reconcile(int opening, int counted, String reason) => _write(
    () async {
      check(physical: true, administrative: true);
      if (opening < 0 || counted < 0 || reason.trim().isEmpty) {
        throw ArgumentError('راجع رصيد البداية والنقدية المعدودة والملاحظات.');
      }
      final day = clock().toIso8601String().substring(0, 10);
      final today = (await db.list('document')).where(
        (d) =>
            DateTime.tryParse(
              d['at'] as String? ?? '',
            )?.toLocal().toIso8601String().startsWith(day) ==
            true,
      );
      final expected = opening + cashNet(today);
      final doc = <String, dynamic>{
        'id': uuid(),
        'version': 1,
        'type': 'reconciliation',
        'at': clock().toUtc().toIso8601String(),
        'opening_minor': opening,
        'counted_minor': counted,
        'expected_minor': expected,
        'difference_minor': counted - expected,
        'reason': reason,
      };
      await _commit('reconciliation', doc, [change('document', doc)]);
    },
  );
  Future<void> mirror(String documentId, String reference) => _write(() async {
    check(physical: true);
    if (reference.trim().isEmpty) {
      throw ArgumentError('لازم رقم الحركة من فارمافلاي.');
    }
    final record = await db.get('mirror-$documentId');
    if (record == null) throw ArgumentError('سجل المراجعة مش موجود.');
    final version = record['version'] as int? ?? 0;
    await _commit(
      'mirror',
      {'id': uuid()},
      [
        change('mirror', {
          ...record,
          'version': version + 1,
          'legacy_reference': reference.trim(),
          'mirrored_at': clock().toUtc().toIso8601String(),
        }, version),
      ],
    );
  });
  Future<void> importReviewed(ImportPreview preview) => _write(() async {
    check(physical: true, administrative: true);
    final importId = 'import-${preview.checksum}-${preview.kind.name}';
    if (await db.get(importId) != null) {
      throw StateError('الملف ده اتستورد قبل كده.');
    }
    if (!preview.ready) {
      throw StateError('راجع كل الأخطاء والمطابقات الأول.');
    }
    if (preview.kind == ImportKind.stockSnapshot &&
        (await db.list('document')).any(
          (d) => [
            'sale',
            'purchase',
            'customer_return',
            'supplier_return',
          ].contains(d['type']),
        )) {
      throw StateError(
        'Stock snapshots cannot overwrite stock after trading starts. Archive this export and reconcile differences manually.',
      );
    }
    final changes = <Json>[], decisions = <Json>[];
    final openingProducts = <String, Json>{}, openingVersions = <String, int>{};
    final used = <String>{};
    for (final row in preview.rows) {
      final v = Map<String, dynamic>.from(row.value);
      if (preview.kind == ImportKind.products ||
          preview.kind == ImportKind.stockSnapshot) {
        final id = row.decision != null && row.decision != 'new'
            ? row.decision!
            : const Uuid().v5(
                Namespace.url.value,
                'pharmafly:${v['source_key']}',
              );
        if (!used.add(id) && preview.kind != ImportKind.stockSnapshot) {
          throw StateError(
            'Two rows resolve to the same product. Review duplicates.',
          );
        }
        final existing = await db.get(id),
            version = existing?['version'] as int? ?? 0;
        if (existing != null && row.decision == 'new') {
          throw StateError('الكود ده موجود قبل كده؛ اختار «نفس الصنف».');
        }
        if (existing != null &&
            (existing['pack_units'] != v['pack_units'] ||
                (existing['strength'] ?? '') != (v['strength'] ?? '') ||
                (existing['manufacturer'] ?? '') != (v['manufacturer'] ?? '') ||
                (existing['dosage_form'] ?? '') != (v['dosage_form'] ?? ''))) {
          throw StateError(
            'Strength, manufacturer, form or pack differs; preserve it as a different product with its own source ID.',
          );
        }
        final aliases = <String>{
          ...(existing?['aliases'] as List? ?? []).cast<String>(),
          v['name'] as String,
        };
        final batches = preview.kind == ImportKind.stockSnapshot
            ? <Json>[
                ...(openingProducts[id]?['batches'] as List? ?? [])
                    .cast<Json>(),
                <String, dynamic>{
                  'id': uuid(),
                  'batch_number': v['batch_number'],
                  'quantity': v['quantity'],
                  'expiry_date': v['expiry_date'],
                  'cost_minor': v['cost_minor'],
                  'source': importId,
                },
              ]
            : existing?['batches'] ?? [];
        final product = {
          ...?existing,
          ...v,
          'id': id,
          'name': existing?['name'] ?? v['name'],
          'aliases': aliases.toList(),
          'batches': batches,
          'version': version + 1,
        };
        product.remove('quantity');
        product.remove('expiry_date');
        product.remove('batch_number');
        if (openingProducts.containsKey(id) &&
            [
              'name',
              'strength',
              'pack_units',
              'manufacturer',
              'dosage_form',
            ].any((k) => openingProducts[id]![k] != product[k])) {
          throw StateError(
            'Opening batches disagree on product identity. Review the export.',
          );
        }
        openingProducts[id] = product;
        openingVersions[id] = version;
        decisions.add({
          'row': row.number,
          'product_id': id,
          'decision': row.decision ?? 'new',
        });
      } else if (preview.kind == ImportKind.suppliers ||
          preview.kind == ImportKind.customers) {
        final kind = preview.kind == ImportKind.suppliers
            ? 'supplier'
            : 'customer';
        final id = const Uuid().v5(
          Namespace.url.value,
          'pharmafly:$kind:${v['source_id']}',
        );
        final existing = await db.get(id),
            version = existing?['version'] as int? ?? 0;
        changes.add(
          change(kind, {...v, 'id': id, 'version': version + 1}, version),
        );
      } else {
        final id = const Uuid().v5(
          Namespace.url.value,
          'legacy:${preview.kind.name}:${v['party_type']}:${v['party_id']}:${v['reference']}',
        );
        if (await db.get(id) != null) {
          throw StateError(
            'Legacy reference already imported: ${v['reference']}',
          );
        }
        final partyKind = v['party_type'] == 'supplier'
            ? 'supplier'
            : 'customer';
        final matches = (await db.list(partyKind))
            .where(
              (p) =>
                  p['source_id'] == v['party_id'] || p['id'] == v['party_id'],
            )
            .toList();
        if (preview.kind == ImportKind.openingBalances && matches.length != 1) {
          throw StateError(
            'Import the matching $partyKind directory first: ${v['party_id']}',
          );
        }
        final resolvedParty = matches.length == 1
            ? matches.single['id']
            : v['party_id'];
        final trialMatches = <String>[];
        for (final mirror in await db.list('mirror')) {
          if (mirror['legacy_reference'] != v['reference']) continue;
          final trial = await db.get(mirror['document_id'] as String);
          if (trial?['party_id'] == resolvedParty &&
              trial?['total_minor'] == (v['balance_minor'] as int).abs()) {
            trialMatches.add(mirror['document_id'] as String);
          }
        }
        final record = {
          ...v,
          'party_id': resolvedParty,
          if (preview.kind == ImportKind.history)
            'trial_document_ids': trialMatches,
          if (preview.kind == ImportKind.history)
            'reconciliation_required': trialMatches.length != 1,
          'id': id,
          'version': 1,
          'source_import': importId,
          'type': preview.kind == ImportKind.history
              ? 'historical_archive'
              : 'opening_balance',
          'at': v['date'],
          'source': row.source,
        };
        changes.add(change('document', record));
      }
    }
    for (final e in openingProducts.entries) {
      changes.add(change('product', e.value, openingVersions[e.key]!));
    }
    final doc = <String, dynamic>{
      'id': uuid(),
      'import_id': importId,
      'kind': preview.kind.name,
    };
    await _commit('import', doc, changes);
    await db.put('import', {
      'id': importId,
      'name': preview.name,
      'checksum': preview.checksum,
      'kind': preview.kind.name,
      'bytes': base64Encode(preview.bytes),
      'mapping': preview.mapping,
      'rows': preview.rows.map((r) => r.source).toList(),
      'decisions': decisions,
      'at': clock().toUtc().toIso8601String(),
      'missing': ImportService.fields
          .where((f) => !preview.mapping.containsKey(f))
          .toList(),
    });
    await db.put('mapping', {
      'id': 'mapping-${preview.kind.name}',
      'mapping': preview.mapping,
    });
    await db.remove(
      'import_review',
      'import-review-${preview.checksum}-${preview.kind.name}',
    );
  });
  Future<void> saveImportReview(ImportPreview preview) => _write(() async {
    check(administrative: true);
    await db.put('import_review', {
      'id': 'import-review-${preview.checksum}-${preview.kind.name}',
      'name': preview.name,
      'kind': preview.kind.name,
      'bytes': base64Encode(preview.bytes),
      'mapping': preview.mapping,
      'decisions': {
        for (final row in preview.rows) '${row.number}': row.decision,
      },
      'at': clock().toUtc().toIso8601String(),
    });
    await db.put('mapping', {
      'id': 'mapping-${preview.kind.name}',
      'mapping': preview.mapping,
    });
  });
  Future<String> attach(List<int> bytes, String name, String purpose) =>
      _write(() async {
        check(administrative: true);
        if (bytes.length > 10 * 1024 * 1024) {
          throw ArgumentError('أقصى حجم للمرفق 10 ميجا.');
        }
        final id = uuid(),
            hash = (await Sha256().hash(
              bytes,
            )).bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
        final mime = name.toLowerCase().endsWith('.png')
            ? 'image/png'
            : name.toLowerCase().endsWith('.webp')
            ? 'image/webp'
            : 'image/jpeg';
        final record = <String, dynamic>{
          'id': id,
          'version': 1,
          'name': name,
          'purpose': purpose,
          'storage_path': '$pharmacyId/$actorId/$id',
          'mime_type': mime,
          'size': bytes.length,
          'sha256': hash,
          'at': clock().toUtc().toIso8601String(),
        };
        await _commit('attachment', {'id': id}, [change('attachment', record)]);
        await db.put('attachment', {...record, 'bytes': base64Encode(bytes)});
        return id;
      });
  Future<List<int>> backup(String password) async {
    check();
    if (!owner) {
      throw StateError('محتاج صلاحية المدير.');
    }
    if (password.length < 12) {
      throw ArgumentError('كلمة سر النسخة الاحتياطية لازم 12 حرف على الأقل.');
    }
    final salt = SecretKeyData.random(length: 16).bytes;
    final key = await Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 210000,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
    final payload = await Vault(key).seal(await db.snapshot());
    return utf8.encode(
      jsonEncode({
        'format': 'pharmacy-backup-v1',
        'salt': base64Encode(salt),
        'payload': payload,
      }),
    );
  }

  Future<void> restore(List<int> bytes, String password) => _write(() async {
    check(administrative: true);
    final existing = await db
        .customSelect("SELECT COUNT(*) AS n FROM records WHERE kind <> 'meta'")
        .getSingle();
    if (existing.read<int>('n') > 0 || (await db.queue()).isNotEmpty) {
      throw StateError('الاسترجاع بيتعمل على قاعدة بيانات فاضية بس.');
    }
    final envelope = jsonDecode(utf8.decode(bytes)) as Json;
    if (envelope['format'] != 'pharmacy-backup-v1') {
      throw ArgumentError('صيغة النسخة الاحتياطية مش مدعومة.');
    }
    final key =
        await Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 210000,
          bits: 256,
        ).deriveKey(
          secretKey: SecretKey(utf8.encode(password)),
          nonce: base64Decode(envelope['salt'] as String),
        );
    final snapshot =
        await Vault(key).unseal(envelope['payload'] as String) as Json;
    if (snapshot['format'] != 1) {
      throw ArgumentError('صيغة قاعدة البيانات مش مدعومة.');
    }
    for (final item in (snapshot['records'] as List).cast<Json>()) {
      await db.put(item['kind'] as String, item['record'] as Json);
    }
    for (final row in (snapshot['outbox'] as List).cast<Json>()) {
      final cmd = row['command'] as Json;
      await db.enqueue(cmd);
      await db.state(
        cmd['id'] as String,
        row['state'] as String,
        row['error'] as String?,
      );
    }
  });
}
