import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../models/customer_model.dart';
import '../models/medicine_model.dart';
import '../models/order_model.dart';
import '../services/receipt_service.dart';
import '../core/supabase_service.dart';
import '../core/session_controller.dart' show userErrorText;
import '../data/ledger.dart';
import '../data/sale_discount.dart';
import '../data/pharmacy_rules.dart';
import 'inventory_provider.dart';

class PosCartItem {
  final MedicineModel medicine;
  int quantity;
  double customPrice;
  int unitSize;
  SaleDiscount discountRule;
  int get lineDiscountMinor =>
      discountRule.on(piastres(customPrice) * quantity);
  double get lineDiscount => lineDiscountMinor / 100;
  set lineDiscount(double v) => discountRule = SaleDiscount(value: piastres(v));
  String? instructions;
  final bool manual;
  final String? manualReason;

  /// Sold while the recorded stock was zero or not enough ("بيع على أي حال").
  bool stockOverride;

  PosCartItem({
    required this.medicine,
    this.quantity = 1,
    double? customPrice,
    this.unitSize = 1,
    double lineDiscount = 0,
    this.instructions,
    this.manual = false,
    this.manualReason,
    this.stockOverride = false,
  }) : customPrice = customPrice ?? medicine.price,
       discountRule = SaleDiscount(value: piastres(lineDiscount));

  int get netMinor => (piastres(customPrice) * quantity) - lineDiscountMinor;
  double get totalPrice => netMinor / 100;
}

class PosProvider extends ChangeNotifier {
  final List<PosCartItem> _cart = [];
  CustomerModel? _selectedCustomer;
  SaleDiscount invoiceDiscountRule = const SaleDiscount();
  double _deliveryFee = 0.0;
  String _paymentMethod = 'cash'; // 'cash' or 'deferred' (آجل)
  double _receivedAmount = 0.0;
  bool saving = false;
  int focusRequest = 0;
  String? selectedProductId;
  void focusSearch() {
    focusRequest++;
    notifyListeners();
  }

  String? error;
  String _checkoutId = const Uuid().v4();

  List<PosCartItem> get cart => _cart;
  CustomerModel? get selectedCustomer => _selectedCustomer;
  int get subtotalMinor => _cart.fold(0, (sum, item) => sum + item.netMinor);
  int get discountMinor => invoiceDiscountRule.on(subtotalMinor);
  int get grandTotalMinor {
    final raw = subtotalMinor + piastres(_deliveryFee) - discountMinor;
    return raw < 0 ? 0 : raw;
  }

  double get discount => discountMinor / 100;
  double get deliveryFee => _deliveryFee;
  String get paymentMethod => _paymentMethod;
  double get receivedAmount => _receivedAmount;

  double get subtotal => subtotalMinor / 100;
  double get grandTotal => grandTotalMinor / 100;
  double get changeDue =>
      (_receivedAmount - grandTotal).clamp(0.0, double.infinity);

  void addToCart(
    MedicineModel medicine, {
    int quantity = 1,
    bool stockOverride = false,
  }) {
    if (saving) return;
    if (quantity <= 0) {
      throw ArgumentError('الكمية لازم تكون أكبر من صفر.');
    }
    if (medicine.saleStatus.hardBlocked) {
      throw StateError(
        '${medicine.name}: ${medicine.saleStatus.label} — لا يمكن بيعه. اختر بديلاً.',
      );
    }
    selectedProductId = medicine.id;
    final product =
        SupabaseService.instance.repository?.productIndex[medicine.id];
    final size = product?.pack ?? 1;
    final index = _cart.indexWhere(
      (item) => item.medicine.id == medicine.id && item.unitSize == size,
    );
    if (index >= 0 && stockOverride) {
      for (final c in _cart) {
        if (!c.manual && c.medicine.id == medicine.id) {
          c.stockOverride = true;
        }
      }
      _cart[index].quantity += quantity;
    } else if (index >= 0) {
      _cart[index].quantity += quantity;
    } else {
      _cart.add(
        PosCartItem(
          medicine: medicine,
          quantity: quantity,
          unitSize: size,
          customPrice:
              (product?.priceFor(size) ?? piastres(medicine.price)) / 100,
          stockOverride: stockOverride,
        ),
      );
    }
    notifyListeners();
  }

  int cartBaseUnitsFor(String productId) {
    var total = 0;
    for (final c in _cart) {
      if (!c.manual && c.medicine.id == productId) {
        total += c.quantity * c.unitSize;
      }
    }
    return total;
  }

  bool hasStockOverrideFor(String productId) => _cart.any(
    (c) => !c.manual && c.medicine.id == productId && c.stockOverride,
  );

  /// Products in the cart whose quantity is more than the recorded sellable
  /// stock and that the cashier has not yet allowed to "sell anyway".
  /// Quantities are base units (pieces), summed over every unit size.
  List<({String id, String name, int have, int need})> shortStockLines() {
    final repo = SupabaseService.instance.repository;
    if (repo == null) return const [];
    final now = repo.clock();
    final need = <String, int>{};
    for (final c in _cart) {
      if (c.manual || c.stockOverride) continue;
      need[c.medicine.id] =
          (need[c.medicine.id] ?? 0) + c.quantity * c.unitSize;
    }
    final result = <({String id, String name, int have, int need})>[];
    for (final e in need.entries) {
      final product = repo.productIndex[e.key];
      if (product == null) continue;
      final have = product.usable(now);
      if (e.value > have) {
        result.add((id: e.key, name: product.name, have: have, need: e.value));
      }
    }
    return result;
  }

  /// Cashier confirmed "بيع على أي حال": the missing units are posted against
  /// the virtual batch `unrecorded-stock` for the owner to correct later.
  void allowShortStock(Iterable<String> productIds) {
    if (saving) return;
    final ids = productIds.toSet();
    for (final c in _cart) {
      if (ids.contains(c.medicine.id)) c.stockOverride = true;
    }
    notifyListeners();
  }

  void addManualItem({
    required String name,
    required double price,
    required int quantity,
    required String reason,
  }) {
    if (saving) return;
    selectedProductId = null;
    if (name.trim().isEmpty ||
        quantity <= 0 ||
        piastres(price) <= 0 ||
        reason.trim().isEmpty) {
      throw ArgumentError('راجع بيانات الصنف اليدوي.');
    }
    _cart.add(
      PosCartItem(
        medicine: MedicineModel(
          id: 'manual:${const Uuid().v4()}',
          name: name.trim(),
          genericName: '',
          price: price,
        ),
        quantity: quantity,
        customPrice: price,
        manual: true,
        manualReason: reason.trim(),
      ),
    );
    notifyListeners();
  }

  void updateQuantity(int index, int newQuantity) {
    if (saving) return;
    if (index >= 0 && index < _cart.length) {
      if (newQuantity <= 0) {
        removeFromCart(index);
      } else {
        final item = _cart[index];
        final before = item.quantity;
        item.quantity = newQuantity;
        try {
          item.discountRule.on(piastres(item.customPrice) * newQuantity);
          invoiceDiscountRule.on(piastres(subtotal));
        } catch (_) {
          item.quantity = before;
          rethrow;
        }
      }
      notifyListeners();
    }
  }

  void setUnit(int index, int size) {
    if (saving) return;
    final item = _cart[index];
    if (item.manual) return;
    final product =
        SupabaseService.instance.repository!.productIndex[item.medicine.id]!;
    final beforeSize = item.unitSize,
        beforePrice = item.customPrice,
        beforeQty = item.quantity;
    item.unitSize = size;
    item.customPrice = product.priceFor(size) / 100;
    item.quantity = 1;
    try {
      item.discountRule.on(piastres(item.customPrice));
      invoiceDiscountRule.on(piastres(subtotal));
    } catch (_) {
      item.unitSize = beforeSize;
      item.customPrice = beforePrice;
      item.quantity = beforeQty;
      rethrow;
    }
    notifyListeners();
  }

  void setLineDiscount(int index, double value) =>
      setItemDiscount(index, SaleDiscount(value: piastres(value)));

  void removeFromCart(int index) {
    if (saving) return;
    if (index >= 0 && index < _cart.length) {
      final removed = _cart.removeAt(index);
      try {
        invoiceDiscountRule.on(piastres(subtotal));
      } catch (_) {
        _cart.insert(index, removed);
        rethrow;
      }
      notifyListeners();
    }
  }

  bool canDecrementQuantity(int index) {
    if (index < 0 || index >= _cart.length) return false;
    final item = _cart[index];
    return item.quantity > 1 || (!item.manual && item.unitSize > 1);
  }

  void decrementQuantity(int index) {
    if (saving || index < 0 || index >= _cart.length) return;
    final item = _cart[index];
    if (item.quantity > 1) {
      updateQuantity(index, item.quantity - 1);
      return;
    }
    if (item.manual || item.unitSize <= 1) return;
    final product =
        SupabaseService.instance.repository?.productIndex[item.medicine.id];
    final strip = product?.stripUnits;
    final nextUnit = (strip != null &&
            strip > 1 &&
            strip < item.unitSize &&
            item.unitSize % strip == 0)
        ? strip
        : 1;
    final nextQty = (item.unitSize ~/ nextUnit) - 1;
    if (nextQty < 1) return;
    final beforeSize = item.unitSize,
        beforePrice = item.customPrice,
        beforeQty = item.quantity;
    item.unitSize = nextUnit;
    item.customPrice =
        (product != null
            ? product.priceFor(nextUnit)
            : piastres(item.medicine.price) * nextUnit) /
        100;
    item.quantity = nextQty;
    try {
      item.discountRule.on(piastres(item.customPrice) * nextQty);
      invoiceDiscountRule.on(subtotalMinor);
    } catch (_) {
      item.unitSize = beforeSize;
      item.customPrice = beforePrice;
      item.quantity = beforeQty;
      rethrow;
    }
    notifyListeners();
  }

  void clearCart({bool committed = false}) {
    if (saving && !committed) return;
    _checkoutId = const Uuid().v4();
    _cart.clear();
    _selectedCustomer = null;
    invoiceDiscountRule = const SaleDiscount();
    _deliveryFee = 0.0;
    _paymentMethod = 'cash';
    _receivedAmount = 0.0;
    notifyListeners();
  }

  void setCustomer(CustomerModel? customer) {
    if (saving) return;
    _selectedCustomer = customer;
    notifyListeners();
  }

  void setDiscount(double disc) =>
      setInvoiceDiscount(SaleDiscount(value: piastres(disc)));
  void setInvoiceDiscount(SaleDiscount rule) {
    if (saving) return;
    final sub = subtotalMinor;
    rule.on(sub);
    if (_cart.isNotEmpty && sub + piastres(_deliveryFee) - rule.on(sub) <= 0) {
      throw ArgumentError('إجمالي الفاتورة لازم يكون أكبر من صفر.');
    }
    invoiceDiscountRule = rule;
    notifyListeners();
  }

  void setItemDiscount(int index, SaleDiscount rule) {
    if (saving) return;
    final item = _cart[index];
    rule.on(piastres(item.customPrice) * item.quantity);
    final before = item.discountRule;
    item.discountRule = rule;
    try {
      invoiceDiscountRule.on(piastres(subtotal));
    } catch (_) {
      item.discountRule = before;
      rethrow;
    }
    notifyListeners();
  }

  void setDeliveryFee(double fee) {
    if (saving) return;
    _deliveryFee = fee;
    notifyListeners();
  }

  /// New sales are cash (نقدي) or credit (آجل) only.
  void setPaymentMethod(String method) {
    if (saving) return;
    _paymentMethod = method == 'deferred' ? 'deferred' : 'cash';
    notifyListeners();
  }

  void setReceivedAmount(double amount) {
    if (saving) return;
    _receivedAmount = amount;
    notifyListeners();
  }

  // Complete checkout
  Future<OrderModel?> completeSale({
    required InventoryProvider inventoryProvider,
    required String pharmacyName,
    required String pharmacyPhone,
    required String pharmacyAddress,
    required String currency,
    bool printReceipt = false,
    double paperWidth = 80,
  }) async {
    if (_cart.isEmpty || saving) return null;
    saving = true;
    error = null;
    notifyListeners();
    try {
      final orderId = _checkoutId;

      final repo = SupabaseService.instance.repository;
      if (repo == null) throw StateError('سجل دخول قبل البيع.');
      final total = grandTotalMinor;
      if (total <= 0) {
        throw StateError('إجمالي الفاتورة لازم يكون أكبر من صفر (مينفعش فاتورة بصفر جنيه).');
      }
      final paid = salePaidMinor(
        method: _paymentMethod,
        received: piastres(_receivedAmount),
        total: total,
      );
      if (paid < total &&
          (_selectedCustomer == null ||
              _selectedCustomer!.id.trim().isEmpty)) {
        throw StateError(creditNeedsCustomerMessage);
      }
      final saved = await repo.postSale(
        id: orderId,
        lines: _cart
            .map(
              (c) => c.manual
                  ? SaleLine.manual(
                      c.medicine.name,
                      c.quantity,
                      piastres(c.customPrice),
                      reason: c.manualReason!,
                      discount: c.lineDiscountMinor,
                    )
                  : SaleLine(
                      c.medicine.id,
                      c.quantity,
                      piastres(c.customPrice),
                      unitSize: c.unitSize,
                      discount: c.lineDiscountMinor,
                      overrideStock: c.stockOverride,
                    ),
            )
            .toList(),
        invoiceDiscount: discountMinor,
        deliveryFee: piastres(_deliveryFee),
        paid: paid,
        method: _paymentMethod,
        customerId: _selectedCustomer?.id,
        customerName: _selectedCustomer?.name,
        customerPhone: _selectedCustomer?.phone,
      );

      final order = SupabaseService.instance.orderFromDocument(saved);

      // Clear immediately after the durable commit; printing never repeats checkout.
      clearCart(committed: true);
      if (printReceipt) {
        try {
          await ReceiptService.printOrderReceipt(
            order: SupabaseService.instance.orderFromDocument(saved),
            pharmacyName: pharmacyName,
            pharmacyPhone: pharmacyPhone,
            pharmacyAddress: pharmacyAddress,
            currency: currency,
            paperWidth: paperWidth,
          );
        } catch (e) {
          debugPrint('Print error: $e');
        }
      }

      return order;
    } catch (e) {
      error = userErrorText(e);
      return null;
    } finally {
      saving = false;
      notifyListeners();
    }
  }
}

/// Shown when the sale leaves money unpaid but no customer account is chosen.
const creditNeedsCustomerMessage =
    'البيع ده فيه مبلغ متبقي (آجل أو دفع جزئي)، ولازم تختار العميل الأول: '
    'دوس «عميل للآجل» واختار عميل مسجل أو اكتب اسمه ورقم تليفونه. '
    'لو العميل دفع كامل، دوس «المدفوع نفس الصافي» أو سيب خانة المدفوع فاضية.';

/// Amount actually paid at the counter, in piastres.
///  * card / wallet: always the full total.
///  * cash: an empty (0) paid box means the customer paid in full; the cashier
///    only types an amount to give change or to record a partial payment.
///  * deferred (آجل): whatever was received now, 0 by default.
int salePaidMinor({
  required String method,
  required int received,
  required int total,
}) {
  if (method == 'card' || method == 'vodafone_cash') return total;
  if (method == 'cash' && received <= 0) return total;
  return received.clamp(0, total);
}
