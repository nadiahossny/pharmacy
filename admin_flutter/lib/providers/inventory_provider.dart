import 'dart:async';
import 'package:flutter/material.dart';
import '../core/supabase_service.dart';
import '../models/medicine_model.dart';
import '../data/catalog_search.dart';
import '../data/ledger.dart';
import '../data/pharmacy_rules.dart';

/// Totals shown at the top of Inventory and Reports. Computed once per
/// catalog refresh (never inside build()).
class InventoryTotals {
  final double costValue, saleValue, avgMarginPct;
  final int items, sellable, zeroStock, low, expiredOnly, undated, estimated;
  const InventoryTotals({
    this.costValue = 0,
    this.saleValue = 0,
    this.avgMarginPct = 0,
    this.items = 0,
    this.sellable = 0,
    this.zeroStock = 0,
    this.low = 0,
    this.expiredOnly = 0,
    this.undated = 0,
    this.estimated = 0,
  });

  static InventoryTotals of(Iterable<MedicineModel> list) {
    var cost = 0.0, sale = 0.0;
    var items = 0, sellable = 0, zero = 0, low = 0, expired = 0;
    var undated = 0, estimated = 0;
    for (final m in list) {
      if (!m.isActive) continue;
      items++;
      final qty = m.stockQuantity > 0 ? m.stockQuantity : 0;
      final c = m.costPrice.isFinite ? m.costPrice : 0.0;
      final p = m.price.isFinite ? m.price : 0.0;
      cost += c * qty;
      sale += p * qty;
      if (m.isExpiredOnly) {
        expired++;
      } else if (m.isOutOfStock) {
        zero++;
      } else {
        sellable++;
        if (m.isLowStock) low++;
      }
      if (m.needsExpiryDate) undated++;
      if (m.costSource.isEstimate && qty > 0) estimated++;
    }
    final margin = sale > 0 ? (sale - cost) / sale * 100 : 0.0;
    return InventoryTotals(
      costValue: cost,
      saleValue: sale,
      avgMarginPct: margin.isFinite ? margin : 0,
      items: items,
      sellable: sellable,
      zeroStock: zero,
      low: low,
      expiredOnly: expired,
      undated: undated,
      estimated: estimated,
    );
  }
}

class InventoryProvider extends ChangeNotifier {
  /// Search waits this long after the last keystroke. Barcode scanners end
  /// with Enter, and Enter always searches immediately.
  static const searchDebounce = Duration(milliseconds: 250);
  static const pageSize = 50;

  List<MedicineModel> _medicines = [];
  bool _isLoading = false;
  String _searchQuery = '';
  String? _selectedCategory;
  String _stockFilter =
      'all'; // all, in_stock, low_stock, out_of_stock, expired, needs_expiry
  CatalogSearch _search = CatalogSearch([]);
  Map<String, MedicineModel> _byId = {};
  Map<String, List<MedicineModel>> _byIngredient = {};
  InventoryTotals _totals = const InventoryTotals();
  List<Product>? _sourceProducts;
  Timer? _debounce;

  // Memoized results; invalidated when the catalog or the filters change.
  List<MedicineModel>? _filtered;
  List<MedicineModel>? _shortageCache;
  List<Map<String, dynamic>>? _expiringCache;
  final Map<String, List<MedicineModel>> _searchCache = {};
  int _focusRequest = 0;

  int get focusRequest => _focusRequest;
  void focusSearch() {
    _focusRequest++;
    notifyListeners();
  }

  /// Archived (inactive) items are hidden from search and sale unless asked.
  /// Exact barcode / code hit for a scanner, preferring sellable stock.
  MedicineModel? exactCodeMatch(String query) {
    final hits = exactCodeMatches(query);
    return hits.isEmpty ? null : hits.first;
  }

  /// Every active item carrying this barcode / code (several items may share
  /// one barcode), sellable stock first. The cashier picks when > 1.
  List<MedicineModel> exactCodeMatches(String query) {
    final hits = _search
        .exactCodes(query)
        .map((id) => _byId[id])
        .whereType<MedicineModel>()
        .where((m) => m.isActive)
        .toList();
    hits.sort((a, b) => _stockTier(a.id).compareTo(_stockTier(b.id)));
    return hits;
  }

  List<MedicineModel> searchAll(String query, {bool includeArchived = false}) {
    final key = '$includeArchived|$query';
    final cached = _searchCache[key];
    if (cached != null) return cached;
    if (_searchCache.length > 64) _searchCache.clear();
    return _searchCache[key] = _search
        .search(query, tier: _stockTier)
        .map((id) => _byId[id])
        .whereType<MedicineModel>()
        .where((m) => includeArchived || m.isActive)
        .toList(growable: false);
  }

  /// Search order: sellable stock first, then zero stock (still sellable
  /// with the cashier override), then expired-only and archived items.
  int _stockTier(String id) {
    final m = _byId[id];
    if (m == null || !m.isActive) return 3;
    if (m.stockQuantity > 0) return 0;
    return m.isExpiredOnly ? 2 : 1;
  }

  List<MedicineModel> get medicines => _medicines;
  bool get isLoading => _isLoading;
  String get searchQuery => _searchQuery;
  String? get selectedCategory => _selectedCategory;
  String get stockFilter => _stockFilter;
  InventoryTotals get totals => _totals;
  MedicineModel? byId(String id) => _byId[id];

  List<String> get categories {
    final set = <String>{'All'};
    for (final m in _medicines) {
      if (m.category.isNotEmpty) set.add(m.category);
    }
    return set.toList();
  }

  List<MedicineModel> get filteredMedicines =>
      _filtered ??= searchAll(_searchQuery)
          .where((med) {
            if (_selectedCategory != null &&
                _selectedCategory != 'All' &&
                med.category != _selectedCategory) {
              return false;
            }
            return switch (_stockFilter) {
              'low_stock' => med.isLowStock,
              'out_of_stock' => med.isOutOfStock,
              'expired' => med.isExpiredOnly,
              'needs_expiry' => med.needsExpiryDate,
              'in_stock' => !med.isLowStock && !med.isOutOfStock,
              _ => true,
            };
          })
          .toList(growable: false);

  /// One page (50 rows) of the filtered list. Pages count from 0.
  List<MedicineModel> page(int index) {
    final all = filteredMedicines;
    final start = (index * pageSize).clamp(0, all.length);
    return all.sublist(start, (start + pageSize).clamp(0, all.length));
  }

  int get pageCount => (filteredMedicines.length + pageSize - 1) ~/ pageSize;

  // Shortages List (النواقص) - Items at or below their reorder level
  List<MedicineModel> get shortageList =>
      _shortageCache ??= _medicines
          .where((m) => m.isActive && m.stockQuantity <= m.minStockAlert)
          .toList()
        ..sort((a, b) => a.stockQuantity.compareTo(b.stockQuantity));

  // Expiry alerts (الصلاحيات)
  List<Map<String, dynamic>> get expiringSoonBatches {
    if (_expiringCache != null) return _expiringCache!;
    final List<Map<String, dynamic>> list = [];
    for (final med in _medicines) {
      for (final batch in med.batches) {
        // A sold-out batch has nothing left to pull off the shelf.
        if (batch.quantity <= 0) continue;
        if (batch.isExpiringSoon || batch.isExpired) {
          list.add({'medicine': med, 'batch': batch});
        }
      }
    }
    return _expiringCache = list;
  }

  InventoryProvider() {
    loadMedicines();
    SupabaseService.instance.repository?.addListener(_onRepository);
  }
  @override
  void dispose() {
    _debounce?.cancel();
    SupabaseService.instance.repository?.removeListener(_onRepository);
    super.dispose();
  }

  /// The repository notifies several times per write (busy on/off). Only a
  /// new product list means the catalog really changed.
  void _onRepository() {
    final repo = SupabaseService.instance.repository;
    if (repo == null || identical(repo.products, _sourceProducts)) return;
    loadMedicines();
  }

  Future<void> loadMedicines() async {
    _isLoading = true;
    notifyListeners();

    try {
      final repo = SupabaseService.instance.repository;
      _sourceProducts = repo?.products;
      _medicines = await SupabaseService.instance.fetchMedicines();
      _byId = {for (final m in _medicines) m.id: m};
      _byIngredient = {};
      for (final m in _medicines) {
        final key = searchText(m.genericName).trim();
        if (key.isNotEmpty) _byIngredient.putIfAbsent(key, () => []).add(m);
      }
      _search = CatalogSearch(
        repo?.products.map((p) => p.data) ?? _medicines.map((m) => m.toJson()),
      );
      _totals = InventoryTotals.of(_medicines);
      _invalidate();
    } catch (e) {
      debugPrint('Error loading medicines: $e');
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void _invalidate() {
    _filtered = null;
    _shortageCache = null;
    _expiringCache = null;
    _searchCache.clear();
  }

  /// Applies the query now (used for Enter / barcode scans).
  void setSearchQuery(String query) {
    _debounce?.cancel();
    if (query == _searchQuery) return;
    _searchQuery = query;
    _filtered = null;
    notifyListeners();
  }

  /// Applies the query 250 ms after the last keystroke.
  void setSearchQueryDebounced(String query) {
    _debounce?.cancel();
    _debounce = Timer(searchDebounce, () => setSearchQuery(query));
  }

  void setCategory(String? cat) {
    _selectedCategory = cat;
    _filtered = null;
    notifyListeners();
  }

  void setStockFilter(String filter) {
    _stockFilter = filter;
    _filtered = null;
    notifyListeners();
  }

  /// Alternatives (البدائل): pharmacist-approved links first, then items with
  /// the same active ingredient. Sellable items first.
  List<MedicineModel> findSubstitutes(MedicineModel target) {
    final seen = <String>{target.id};
    final result = <MedicineModel>[];
    for (final id in target.substituteIds) {
      final m = _byId[id];
      if (m != null && m.isActive && seen.add(m.id)) result.add(m);
    }
    final key = searchText(target.genericName).trim();
    if (key.isNotEmpty) {
      for (final m in _byIngredient[key] ?? const <MedicineModel>[]) {
        if (m.isActive && seen.add(m.id)) result.add(m);
      }
    }
    int rank(MedicineModel m) => switch (m.saleStatus) {
      SaleStatus.available => 0,
      SaleStatus.low => 1,
      SaleStatus.zeroStock => 2,
      _ => 3,
    };
    result.sort((a, b) => rank(a).compareTo(rank(b)));
    return result;
  }

  /// True when [m] shares the active ingredient with [target] but is not an
  /// explicitly approved substitute (shown with a "same ingredient" label).
  bool isIngredientMatch(MedicineModel target, MedicineModel m) =>
      !target.substituteIds.contains(m.id);

  // Add or update medicine
  Future<void> saveMedicine(
    MedicineModel medicine, {
    bool? manualMinimum,
  }) async {
    await SupabaseService.instance.saveMedicine(
      medicine,
      manualMinimum: manualMinimum,
    );
    final index = _medicines.indexWhere((m) => m.id == medicine.id);
    if (index >= 0) {
      _medicines[index] = medicine;
    } else {
      _medicines.add(medicine);
    }
    _invalidate();
    notifyListeners();
  }

  // Adjust stock
  Future<void> adjustStock(String medicineId, int quantityChange) async {
    final index = _medicines.indexWhere((m) => m.id == medicineId);
    if (index == -1) return;

    final med = _medicines[index];
    final updated = med.copyWith(
      stockQuantity: (med.stockQuantity + quantityChange).clamp(0, 999999),
    );
    _medicines[index] = updated;
    notifyListeners();

    await SupabaseService.instance.adjustMedicineStock(
      medicineId,
      -quantityChange,
    );
  }
}
