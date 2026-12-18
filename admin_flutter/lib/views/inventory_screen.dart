import 'package:flutter/material.dart';
import '../widgets/tap_card.dart';
import '../widgets/missing_product_state.dart';
import '../widgets/manual_entry_dialog.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/derived_reports.dart';
import '../data/ledger.dart';
import '../data/pharmafly_preview.dart';
import '../widgets/app_layout.dart';
import '../models/medicine_model.dart';
import '../providers/app_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/local_reports.dart';
import '../widgets/report_table.dart';
import '../widgets/pharmacy_shortcuts.dart';
import 'pharmafly_import_screen.dart';
import 'product_movement_screen.dart';
import 'smart_shortages_view.dart';
import '../data/pharmacy_rules.dart';
import '../widgets/status_pill.dart';

class InventoryScreen extends StatefulWidget {
  final VoidCallback? onManageCatalog;
  final int initialTab;
  const InventoryScreen({super.key, this.onManageCatalog, this.initialTab = 0});

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _groupExpiryByMonth = false;
  String _expiryStatusFilter = 'all'; // all | expired | soon | undated
  final TextEditingController _stockSearchCtrl = TextEditingController();
  final TextEditingController _expirySearchCtrl = TextEditingController();
  final FocusNode _stockSearchFocus = FocusNode();
  final FocusNode _expirySearchFocus = FocusNode();
  int _lastFocusRequest = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTab,
    );
  }

  @override
  void dispose() {
    _tabController.dispose();
    _stockSearchCtrl.dispose();
    _expirySearchCtrl.dispose();
    _stockSearchFocus.dispose();
    _expirySearchFocus.dispose();
    super.dispose();
  }

  void _showAddEditMedicineDialog({MedicineModel? medicine}) {
    if (medicine == null) {
      showManualEntry(
        context,
        query: context.read<InventoryProvider>().searchQuery,
      );
      return;
    }
    final inventory = context.read<InventoryProvider>();

    final nameController = TextEditingController(text: medicine.name);
    final nameArController = TextEditingController(text: medicine.nameAr ?? '');
    final genericController = TextEditingController(text: medicine.genericName);
    final categoryController = TextEditingController(text: medicine.category);
    final dosageController = TextEditingController(text: medicine.dosageForm);
    final barcodeController = TextEditingController(
      text: medicine.barcode ?? '',
    );
    final shelfController = TextEditingController(
      text: medicine.shelfLocation ?? '',
    );
    final priceController = TextEditingController(
      text: medicine.price.toString(),
    );
    final costController = TextEditingController(
      text: medicine.costPrice.toString(),
    );
    final stockController = TextEditingController(
      text: medicine.stockQuantity.toString(),
    );
    // Reorder point is typed in packs; blank = automatic (a week of sales).
    final product = context
        .read<SessionController>()
        .repository
        ?.productIndex[medicine.id];
    final packSize = (product?.pack ?? 1) <= 0 ? 1 : (product?.pack ?? 1);
    final autoPacks = product == null
        ? 1
        : (product.autoMinimum / packSize).ceil();
    final minStockController = TextEditingController(
      text: product?.hasManualMinimum == true
          ? (product!.minimum % packSize == 0
                ? '${product.minimum ~/ packSize}'
                : (product.minimum / packSize).toStringAsFixed(2))
          : '',
    );
    bool requiresPrescription = medicine.requiresPrescription;
    var saving = false;

    String cleanNum(String raw) => raw
        .replaceAllMapped(
          RegExp('[٠-٩]'),
          (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
        )
        .replaceAll('٫', '.')
        .replaceAll(',', '')
        .trim();

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('تعديل بيانات الصنف'),
              content: SizedBox(
                width: 600,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: nameController,
                              decoration: const InputDecoration(
                                labelText: 'الاسم التجاري (إنجليزي) *',
                                hintText: 'مثال: Panadol Extra',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: nameArController,
                              decoration: const InputDecoration(
                                labelText: 'الاسم بالعربي',
                                hintText: 'مثال: بنادول إكسترا أقراص',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: genericController,
                        decoration: const InputDecoration(
                          labelText: 'المادة الفعالة *',
                          hintText: 'مثال: Paracetamol + Caffeine',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: categoryController,
                              decoration: const InputDecoration(
                                labelText: 'القسم / التصنيف',
                                hintText: 'مسكنات، مضادات حيوية...',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: dosageController,
                              decoration: const InputDecoration(
                                labelText: 'الشكل الصيدلي',
                                hintText: 'أقراص، شراب، حقن، نقط...',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: barcodeController,
                              decoration: const InputDecoration(
                                labelText: 'الباركود',
                                prefixIcon: Icon(Icons.qr_code_rounded),
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: shelfController,
                              decoration: const InputDecoration(
                                labelText: 'مكان الرف',
                                hintText: 'مثال: A-01-Top',
                                prefixIcon: Icon(Icons.shelves),
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: priceController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: 'سعر البيع للجمهور *',
                                prefixIcon: Icon(Icons.attach_money_rounded),
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: costController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: 'سعر التكلفة (الشراء)',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: stockController,
                              readOnly: true,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText:
                                    'الرصيد — يتغير بالفواتير والاستيراد فقط',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: minStockController,
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                labelText: 'حد الطلب بالعلبة',
                                hintText: 'تلقائي: $autoPacks',
                                helperText: 'فاضي = تلقائي من بيع أسبوع',
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      CheckboxListTile(
                        title: const Text('يتطلب روشتة طبية'),
                        value: requiresPrescription,
                        onChanged: (val) {
                          setDialogState(
                            () => requiresPrescription = val ?? false,
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton.icon(
                  key: const Key('inventory-product-movement'),
                  icon: const Icon(Icons.swap_vert),
                  label: const Text('حركة الصنف'),
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    openPharmacyPage(
                      this.context,
                      ProductMovementScreen(productId: medicine.id),
                      title: 'حركة الصنف',
                    );
                  },
                ),
                if (medicine.undatedQuantity > 0)
                  TextButton.icon(
                    key: const Key('inventory-set-expiry'),
                    icon: const Icon(Icons.event_available_rounded),
                    label: const Text('سجل الصلاحية'),
                    onPressed: () async {
                      Navigator.of(ctx).pop();
                      await _setExpiry(medicine);
                    },
                  ),
                TextButton.icon(
                  key: const Key('inventory-archive-toggle'),
                  icon: Icon(
                    medicine.isActive
                        ? Icons.archive_outlined
                        : Icons.unarchive_outlined,
                  ),
                  label: Text(
                    medicine.isActive ? 'أرشفة الصنف' : 'استرجاع الصنف',
                  ),
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    await _toggleArchive(medicine);
                  },
                ),
                TextButton(
                  onPressed: saving ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('إلغاء'),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          final name = nameController.text.trim();
                          final generic = genericController.text.trim();
                          final price = double.tryParse(
                            cleanNum(priceController.text),
                          );
                          final costText = cleanNum(costController.text);
                          final costPrice = costText.isEmpty
                              ? 0.0
                              : double.tryParse(costText);
                          final minText = cleanNum(minStockController.text);
                          final minPacks = minText.isEmpty
                              ? 0
                              : num.tryParse(minText);
                          final minStock = minPacks == null
                              ? null
                              : (minPacks * packSize).round();
                          if (name.isEmpty ||
                              price == null ||
                              !price.isFinite ||
                              price < 0) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'اكتب اسم الصنف وسعر بيع رقمي صحيح (أكبر من أو يساوي صفر).',
                                ),
                              ),
                            );
                            return;
                          }
                          if (costPrice == null ||
                              !costPrice.isFinite ||
                              costPrice < 0) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              const SnackBar(
                                content: Text('سعر التكلفة لازم يكون رقم غير سالب.'),
                              ),
                            );
                            return;
                          }
                          if (minStock == null || minStock < 0) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              const SnackBar(
                                content: Text('حد الطلب لازم يكون رقم غير سالب.'),
                              ),
                            );
                            return;
                          }
                          try {
                            piastres(price);
                          } catch (e) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              SnackBar(content: Text(userErrorText(e))),
                            );
                            return;
                          }

                          final newMed = MedicineModel(
                            id: medicine.id,
                            name: name,
                            nameAr: nameArController.text.trim().isEmpty
                                ? null
                                : nameArController.text.trim(),
                            genericName: generic,
                            category: categoryController.text.trim().isEmpty
                                ? 'General'
                                : categoryController.text.trim(),
                            dosageForm: dosageController.text.trim().isEmpty
                                ? 'Tablets'
                                : dosageController.text.trim(),
                            barcode: barcodeController.text.trim().isEmpty
                                ? null
                                : barcodeController.text.trim(),
                            shelfLocation: shelfController.text.trim().isEmpty
                                ? null
                                : shelfController.text.trim(),
                            price: price,
                            costPrice: costPrice,
                            stockQuantity: medicine.stockQuantity,
                            minStockAlert: minStock,
                            requiresPrescription: requiresPrescription,
                            substituteIds: medicine.substituteIds,
                            batches: medicine.batches,
                          );

                          setDialogState(() => saving = true);
                          try {
                            await inventory.saveMedicine(
                              newMed,
                              manualMinimum: minText.isNotEmpty,
                            );
                          } catch (e) {
                            if (ctx.mounted) {
                              setDialogState(() => saving = false);
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(content: Text(userErrorText(e))),
                              );
                            }
                            return;
                          }
                          if (!ctx.mounted) return;
                          Navigator.of(ctx).pop();
                          if (mounted) {
                            ScaffoldMessenger.of(this.context).showSnackBar(
                              const SnackBar(
                                content: Text('تم تعديل بيانات الصنف'),
                              ),
                            );
                          }
                        },
                  child: const Text('حفظ التعديلات'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _toggleArchive(MedicineModel medicine) async {
    final repo = context.read<SessionController>().repository;
    if (repo == null) return;
    final archive = medicine.isActive;
    if (archive) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('أرشفة ${medicine.name}؟'),
          content: const Text(
            'الصنف هيختفي من البحث والبيع وقائمة المخزون، لكن فواتيره القديمة '
            'هتفضل زي ما هي. تقدر ترجعه من فلتر "مؤرشف".',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('أرشفة'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await repo.setProductActive(medicine.id, !archive);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(archive ? 'تمت أرشفة الصنف' : 'تم استرجاع الصنف'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(userErrorText(e))));
    }
  }

  Future<void> _setExpiry(MedicineModel medicine) async {
    final repo = context.read<SessionController>().repository;
    if (repo == null) return;
    final product = repo.products.where((p) => p.id == medicine.id).firstOrNull;
    final undated = [
      for (final b in product?.batches ?? const <Json>[])
        if ((b['expiry_date'] as String? ?? '').trim().isEmpty &&
            ((b['quantity'] as num?) ?? 0) > 0)
          b,
    ];
    if (undated.isEmpty) return;
    var batchId = undated.first['id'] as String;
    final dateCtrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('صلاحية ${medicine.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('اكتب التاريخ المطبوع على العبوة. ما تخمنش.'),
              const SizedBox(height: 12),
              if (undated.length > 1)
                DropdownButton<String>(
                  value: batchId,
                  isExpanded: true,
                  items: [
                    for (final b in undated)
                      DropdownMenuItem(
                        value: b['id'] as String,
                        child: Text(
                          '${b['batch_number'] ?? b['id']} · ${b['quantity']}',
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() => batchId = v ?? batchId),
                ),
              TextField(
                key: const Key('inventory-expiry-field'),
                controller: dateCtrl,
                decoration: const InputDecoration(
                  labelText: 'الصلاحية YYYY-MM أو YYYY-MM-DD',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, dateCtrl.text.trim()),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    dateCtrl.dispose();
    if (result == null || result.isEmpty) return;
    final iso = expiryInputToIso(result);
    if (iso == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('اكتب التاريخ كده: 2027-08 أو 2027-08-31'),
        ),
      );
      return;
    }
    try {
      await repo.verifyBatch(
        medicine.id,
        batchId,
        iso,
        null,
        'الصلاحية من العبوة',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تم تسجيل الصلاحية $iso')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(userErrorText(e))));
    }
  }

  // Rows are rebuilt only when the catalog or the stock filter changes —
  // never per keystroke (that recomputation was the main source of lag).
  Object? _rowsKey;
  String? _rowsFilter;
  List<Product> _rowProducts = const [];
  List<List<String>> _rowCells = const [];
  List<List<String>> _staffRowCells = const [];

  static const stockHeaders = [
    'الكود',
    'اسم الصنف',
    'المادة الفعالة / البدائل',
    'الرصيد المتاح',
    'حد الطلب',
    'الحالة',
    'سعر الجمهور',
    'سعر التكلفة',
    'قيمة التكلفة',
    'متوسط الربح',
    'تاريخ الصلاحية',
    'المورد الأساسي',
    'التصنيف',
  ];
  static const ownerOnlyColumns = {7, 8, 9};

  List<List<String>> _stockRows(
    InventoryProvider inventory,
    LocalReports? store,
  ) {
    final repo = context.read<SessionController>().repository;
    if (repo != null && repo.products.isNotEmpty) {
      if (identical(_rowsKey, repo.products) &&
          _rowsFilter == inventory.stockFilter) {
        return _rowCells;
      }
      final now = DateTime.now();
      final all = repo.products.length > 1
          ? repo.products.where((p) => p.id != 'demo-product').toList()
          : repo.products;
      final filter = inventory.stockFilter;
      final products = all.where((p) {
        if (p.id != 'demo-product' && !isValidProductName(p.name)) return false;
        final archived = !p.isActive;
        if (filter == 'archived') return archived;
        if (archived) return false;
        final status = p.saleStatus(now);
        return switch (filter) {
          'needs_expiry' => p.undatedUnits > 0,
          'out_of_stock' => status == SaleStatus.zeroStock,
          'expired' => status == SaleStatus.expiredOnly,
          'low_stock' => status == SaleStatus.low,
          'in_stock' =>
            status == SaleStatus.available || status == SaleStatus.low,
          _ => true,
        };
      }).toList();
      // Items with stock first (stable: catalog order kept inside each group).
      final withStock = <Product>[], without = <Product>[];
      for (final p in products) {
        (p.usable(now) > 0 ? withStock : without).add(p);
      }
      products
        ..clear()
        ..addAll(withStock)
        ..addAll(without);
      String money(num v) => v.isFinite ? v.toStringAsFixed(2) : '0.00';
      _rowsKey = repo.products;
      _rowsFilter = filter;
      _rowProducts = products;
      _rowCells = [
        for (final p in products)
          () {
            final usable = p.usable(now);
            final qty = usable > 0 ? usable : 0;
            final unitCost = p.cost / 100;
            final unitPrice = p.price / 100;
            final costValue = unitCost * qty;
            final margin = PricingRules.marginPct(p.price, p.cost);
            final estimate = p.costSource.isEstimate ? ' (تقديري)' : '';
            final expiry = p.nearestExpiry(now);
            final status = p.saleStatus(now);
            return [
              p.sourceCode,
              p.name,
              '${p.data['generic_name'] ?? ''}',
              packsLabel(usable, packUnits: p.pack, stripUnits: p.stripUnits),
              packsLabel(
                p.minimum,
                packUnits: p.pack,
                stripUnits: p.stripUnits,
              ),
              p.undatedUnits > 0 && status != SaleStatus.expiredOnly
                  ? '${status.label} · تاريخ صلاحية غير محدد'
                  : status.label,
              money(p.priceFor(p.pack) / 100),
              '${money(unitCost * p.pack)}$estimate',
              money(costValue),
              unitPrice > 0 ? '${margin.toStringAsFixed(1)}%' : '—',
              expiry == null
                  ? (p.undatedUnits > 0 ? 'غير محدد' : '—')
                  : '${expiry.year}/${expiry.month.toString().padLeft(2, '0')}',
              p.primaryVendor,
              p.category == 'General' ? 'عام' : p.category,
            ];
          }(),
      ];
      _staffRowCells = [
        for (final r in _rowCells)
          [
            for (var i = 0; i < r.length; i++)
              if (!ownerOnlyColumns.contains(i)) r[i],
          ],
      ];
      return _rowCells;
    }
    _rowProducts = const [];
    final stockReport = store?.report(LegacyReportKind.stock);
    if (stockReport != null && stockReport.rows.isNotEmpty) {
      return stockReport.rows;
    }
    return const [];
  }

  Object? _expiryKey;
  bool? _expiryGrouped;
  (List<String>, List<List<String>>)? _expiryCache;
  Set<String> _expiredThisMonthKeys = const {};
  Object? _filteredExpirySource;
  String? _filteredExpiryQuery;
  String? _filteredExpiryStatus;
  bool? _filteredExpiryGrouped;
  List<List<String>> _filteredExpiryCache = const [];

  (List<String>, List<List<String>>) _expiryTable(
    InventoryProvider inventory,
    LocalReports? store,
  ) {
    final repo = context.read<SessionController>().repository;
    if (repo != null && repo.products.isNotEmpty) {
      if (!identical(_expiryKey, repo.products) ||
          _expiryGrouped != _groupExpiryByMonth) {
        _expiryKey = repo.products;
        _expiryGrouped = _groupExpiryByMonth;
        final now = DateTime.now();
        final todayIso = now.toIso8601String().substring(0, 10);
        final monthDash = todayIso.substring(0, 7);
        final monthSlash = monthDash.replaceAll('-', '/');
        final expKeys = <String>{};
        for (final p in repo.products) {
          if (!p.isActive) continue;
          for (final b in p.batches) {
            if (((b['quantity'] as num?)?.toInt() ?? 0) <= 0) continue;
            final exp = '${b['expiry_date'] ?? ''}'.trim();
            if (exp.startsWith(monthDash) && exp.compareTo(todayIso) < 0) {
              expKeys.add('${p.sourceCode}|$monthSlash');
            }
          }
        }
        _expiredThisMonthKeys = expKeys;
        _expiryCache = _groupExpiryByMonth
            ? DerivedReports.expiryGrouped(repo, isOwner: repo.owner)
            : DerivedReports.expiryDetail(repo);
      }
      return _expiryCache!;
    }
    final expiryReport = store?.report(LegacyReportKind.expiry);
    if (expiryReport != null && expiryReport.rows.isNotEmpty) {
      return (expiryReport.headers, expiryReport.rows);
    }
    return (const [], const []);
  }

  @override
  Widget build(BuildContext context) {
    final inventory = context.watch<InventoryProvider>();
    final app = context.watch<AppProvider>();
    final repo = context.watch<SessionController>().repository;
    final store = repo != null ? LocalReports.of(repo) : null;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (_lastFocusRequest != inventory.focusRequest) {
      _lastFocusRequest = inventory.focusRequest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_tabController.index == 2) {
          _expirySearchFocus.requestFocus();
        } else if (_tabController.index == 0) {
          _stockSearchFocus.requestFocus();
        }
      });
    }
    if (_stockSearchCtrl.text != inventory.searchQuery &&
        !_stockSearchFocus.hasFocus) {
      _stockSearchCtrl.text = inventory.searchQuery;
    }
    if (_expirySearchCtrl.text != inventory.searchQuery &&
        !_expirySearchFocus.hasFocus) {
      _expirySearchCtrl.text = inventory.searchQuery;
    }

    return ListenableBuilder(
      listenable: Listenable.merge([?repo, ?store]),
      builder: (context, _) {
        final stockRows = _stockRows(inventory, store);
        final expiryData = _expiryTable(inventory, store);
        final shortageCount = inventory.totals.zeroStock + inventory.totals.low;
        final expiryRows = expiryData.$2;

        return Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: isDark ? AppColors.surfaceDark : Colors.white,
                border: Border(
                  bottom: BorderSide(
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                  ),
                ),
              ),
              child: AppResponsiveRow(
                children: [
                  Expanded(
                    child: TabBar(
                      controller: _tabController,
                      isScrollable: true,
                      tabs: [
                        Tab(
                          icon: const Icon(Icons.inventory_2_rounded),
                          text: 'المخزون (${stockRows.length})',
                        ),
                        Tab(
                          icon: Badge(
                            label: Text('$shortageCount'),
                            isLabelVisible: shortageCount > 0,
                            backgroundColor: AppColors.statusNew,
                            child: const Icon(Icons.warning_amber_rounded),
                          ),
                          text: 'تقرير النواقص ($shortageCount)',
                        ),
                        Tab(
                          icon: Badge(
                            label: Text('${expiryRows.length}'),
                            isLabelVisible: expiryRows.isNotEmpty,
                            backgroundColor: AppColors.statusCancelled,
                            child: const Icon(Icons.event_busy_rounded),
                          ),
                          text: 'تقرير انتهاء الصلاحية (${expiryRows.length})',
                        ),
                      ],
                    ),
                  ),
                  if (repo?.owner ?? false)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          icon: const Icon(Icons.cloud_upload_outlined),
                          label: const Text('استيراد فارمافلاي'),
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const PharmaflyImportScreen(),
                            ),
                          ),
                        ),
                        FilledButton.icon(
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('إضافة دواء جديد'),
                          onPressed: () => _showAddEditMedicineDialog(),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildAllMedicinesTab(context, inventory, app, stockRows),
                  const SmartShortagesView(),
                  _buildExpiryTab(
                    context,
                    inventory,
                    expiryData.$1,
                    expiryRows,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildAllMedicinesTab(
    BuildContext context,
    InventoryProvider inventory,
    AppProvider app,
    List<List<String>> rows,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isOwner = context.watch<SessionController>().isOwner;
    final headers = [
      for (var i = 0; i < stockHeaders.length; i++)
        if (isOwner || !ownerOnlyColumns.contains(i)) stockHeaders[i],
    ];
    final tokens = searchText(
      inventory.searchQuery,
    ).split(' ').where((s) => s.isNotEmpty).toList();
    final products = _rowProducts;
    final matchingIds = tokens.isEmpty
        ? null
        : inventory
              .searchAll(inventory.searchQuery, includeArchived: true)
              .map((m) => m.id)
              .toSet();
    final filtered = <List<String>>[];
    final staffFiltered = <List<String>>[];
    final filteredProducts = <Product>[];
    final canUseStaffCache = identical(rows, _rowCells) && _staffRowCells.length == rows.length;
    for (var i = 0; i < rows.length; i++) {
      if (matchingIds != null) {
        final p = i < products.length ? products[i] : null;
        final hit = p != null
            ? matchingIds.contains(p.id)
            : tokens.every(searchText(rows[i].join(' ')).contains);
        if (!hit) continue;
      }
      filtered.add(rows[i]);
      if (!isOwner) {
        staffFiltered.add(
          canUseStaffCache
              ? _staffRowCells[i]
              : [
                  for (var c = 0; c < rows[i].length; c++)
                    if (!ownerOnlyColumns.contains(c)) rows[i][c],
                ],
        );
      }
      if (i < products.length) filteredProducts.add(products[i]);
    }
    final totals = inventory.totals;

    final header = <Widget>[
      InventorySummary(
        totals: totals,
        showCost: isOwner,
        onFilter: inventory.setStockFilter,
        onOpenTab: _tabController.animateTo,
      ),
      Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('inventory-search'),
              controller: _stockSearchCtrl,
              focusNode: _stockSearchFocus,
              onChanged: inventory.setSearchQueryDebounced,
              onSubmitted: inventory.setSearchQuery,
              decoration: InputDecoration(
                hintText:
                    'ابحث باسم الصنف، المادة الفعالة، الكود أو الباركود...',
                prefixIcon: const Icon(Icons.search_rounded),
                isDense: true,
                filled: true,
                fillColor: isDark
                    ? AppColors.surfaceDarkElevated
                    : Theme.of(context).colorScheme.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Chips wrap onto a second line on narrow screens instead of
            // overflowing like a SegmentedButton would.
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (value, label) in const [
                  ('all', 'الكل'),
                  ('in_stock', 'متاح'),
                  ('low_stock', 'قارب على النفاد'),
                  ('out_of_stock', 'رصيد صفر'),
                  ('expired', 'منتهي'),
                  ('needs_expiry', 'صلاحية غير محددة'),
                  ('archived', 'مؤرشف'),
                ])
                  ChoiceChip(
                    key: ValueKey('stock-filter-$value'),
                    label: Text(label),
                    selected: inventory.stockFilter == value,
                    onSelected: (_) => inventory.setStockFilter(value),
                  ),
              ],
            ),
          ],
        ),
      ),
    ];
    final table = filtered.isEmpty
        ? MissingProductState(query: inventory.searchQuery)
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ReportTable(
              key: const ValueKey('inventory-stock-table'),
              headers: headers,
              rows: isOwner ? filtered : staffFiltered,
              onRow: !isOwner
                  ? null
                  : (i) {
                      final med = i < filteredProducts.length
                          ? inventory.byId(filteredProducts[i].id)
                          : null;
                      if (med != null) {
                        _showAddEditMedicineDialog(medicine: med);
                      }
                    },
            ),
          );
    // Short windows (laptops at 200% zoom, phones) scroll the summary and
    // filters away instead of squeezing the table to nothing.
    return LayoutBuilder(
      builder: (context, c) {
        final roomy =
            c.maxHeight >= 700 &&
            c.maxWidth >= 900 &&
            MediaQuery.textScalerOf(context).scale(1) <= 1.3;
        if (roomy) {
          return Column(
            children: [
              ...header,
              Expanded(child: table),
            ],
          );
        }
        return ListView(
          children: [
            ...header,
            SizedBox(
              height: c.maxHeight < 420 ? 420 : c.maxHeight,
              child: table,
            ),
          ],
        );
      },
    );
  }

  /// Tapping an expiry row opens the same review / edit / archive dialog as
  /// the stock table (owner only, like there). Rows are matched by الكود.
  void Function(int)? _expiryRowOpener(
    InventoryProvider inventory,
    List<String> headers,
    List<List<String>> rows,
  ) {
    final repo = context.read<SessionController>().repository;
    var codeCol = headers.indexOf('الكود');
    if (codeCol < 0) codeCol = headers.indexOf('ID');
    if (repo == null || !repo.owner || codeCol < 0) return null;
    return (i) {
      if (i >= rows.length || codeCol >= rows[i].length) return;
      final code = rows[i][codeCol].trim();
      final product = repo.products
          .where((p) => p.sourceCode == code || p.id == code)
          .firstOrNull;
      final med = product == null ? null : inventory.byId(product.id);
      if (med != null) _showAddEditMedicineDialog(medicine: med);
    };
  }

  Widget _buildExpiryTab(
    BuildContext context,
    InventoryProvider inventory,
    List<String> headers,
    List<List<String>> rows,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final List<List<String>> filtered;
    if (identical(_filteredExpirySource, rows) &&
        _filteredExpiryQuery == inventory.searchQuery &&
        _filteredExpiryStatus == _expiryStatusFilter &&
        _filteredExpiryGrouped == _groupExpiryByMonth) {
      filtered = _filteredExpiryCache;
    } else {
      final now = DateTime.now();
      final todayMonth =
          '${now.year.toString().padLeft(4, '0')}/${now.month.toString().padLeft(2, '0')}';
      final soonDate = now.add(const Duration(days: 90));
      final soonMonth =
          '${soonDate.year.toString().padLeft(4, '0')}/${soonDate.month.toString().padLeft(2, '0')}';
      final dateCol = _groupExpiryByMonth ? 0 : 4;
      final tokens = searchText(
        inventory.searchQuery,
      ).split(' ').where((s) => s.isNotEmpty).toList();
      filtered = rows.where((r) {
        if (_expiryStatusFilter != 'all') {
          final rawMonth = dateCol < r.length ? r[dateCol].trim() : '';
          final monthMatch = RegExp(r'^\d{4}/\d{2}$').hasMatch(rawMonth);
          final isUndated = !monthMatch;
          final expiredThisMonth =
              !_groupExpiryByMonth &&
              monthMatch &&
              rawMonth == todayMonth &&
              r.isNotEmpty &&
              _expiredThisMonthKeys.contains('${r[0]}|$rawMonth');
          final isExpired =
              monthMatch &&
              (rawMonth.compareTo(todayMonth) < 0 || expiredThisMonth);
          final isSoon =
              monthMatch &&
              !isExpired &&
              rawMonth.compareTo(todayMonth) >= 0 &&
              rawMonth.compareTo(soonMonth) <= 0;
          final statusOk = switch (_expiryStatusFilter) {
            'expired' => isExpired,
            'soon' => isSoon,
            'undated' => isUndated,
            _ => true,
          };
          if (!statusOk) return false;
        }
        if (tokens.isEmpty) return true;
        final text = searchText(r.join(' '));
        return tokens.every(text.contains);
      }).toList();
      _filteredExpirySource = rows;
      _filteredExpiryQuery = inventory.searchQuery;
      _filteredExpiryStatus = _expiryStatusFilter;
      _filteredExpiryGrouped = _groupExpiryByMonth;
      _filteredExpiryCache = filtered;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('expiry-search'),
                controller: _expirySearchCtrl,
                focusNode: _expirySearchFocus,
                onChanged: inventory.setSearchQueryDebounced,
                onSubmitted: inventory.setSearchQuery,
                decoration: InputDecoration(
                  hintText: 'ابحث في الصلاحية باسم الصنف، الكود، أو المورد...',
                  prefixIcon: const Icon(Icons.search_rounded),
                  isDense: true,
                  filled: true,
                  fillColor: isDark
                      ? AppColors.surfaceDarkElevated
                      : Theme.of(context).colorScheme.surfaceContainerLow,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('تفصيلي بالتشغيلة')),
                      ButtonSegment(
                        value: true,
                        label: Text('مجمع بالشهر (YYYY/MM)'),
                      ),
                    ],
                    selected: {_groupExpiryByMonth},
                    onSelectionChanged: (s) =>
                        setState(() => _groupExpiryByMonth = s.first),
                  ),
                  for (final (value, label) in const [
                    ('all', 'الكل'),
                    ('expired', 'منتهي'),
                    ('soon', 'قرب ينتهي (≤ 90 يوم)'),
                    ('undated', 'صلاحية غير محددة'),
                  ])
                    ChoiceChip(
                      key: ValueKey('expiry-filter-$value'),
                      label: Text(label),
                      selected: _expiryStatusFilter == value,
                      onSelected: (_) =>
                          setState(() => _expiryStatusFilter = value),
                    ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text('لا توجد بيانات صلاحية مطابقة حالياً.'),
                )
              : Padding(
                  padding: const EdgeInsets.all(12),
                  child: ReportTable(
                    key: const ValueKey('inventory-expiry-table'),
                    headers: headers,
                    rows: filtered,
                    onRow: _expiryRowOpener(inventory, headers, filtered),
                  ),
                ),
        ),
      ],
    );
  }
}

/// Units of [p] whose expiry date is still unknown.
int undatedUnits(Product p) => p.batches
    .where((b) => (b['expiry_date'] as String? ?? '').trim().isEmpty)
    .fold<int>(0, (sum, b) => sum + ((b['quantity'] as num?)?.toInt() ?? 0));

/// Accepts `YYYY-MM` (meaning the last day of that month, as PharmaFly does)
/// or `YYYY-MM-DD`, with `/` or `-`. Returns an ISO date or null.
String? expiryInputToIso(String input) {
  final m = RegExp(
    r'^(\d{4})[-/](\d{1,2})(?:[-/](\d{1,2}))?$',
  ).firstMatch(input.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!);
  if (mo < 1 || mo > 12) return null;
  final lastDay = DateTime.utc(y, mo + 1, 0).day;
  final d = m.group(3) == null ? lastDay : int.parse(m.group(3)!);
  if (d < 1 || d > lastDay) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  return '$y-${two(mo)}-${two(d)}';
}

/// Top-of-screen totals with plain-Arabic explanations under each number.
class InventorySummary extends StatelessWidget {
  final InventoryTotals totals;
  final bool showCost;

  /// Applies a stock filter chip (in_stock, out_of_stock, ...) to the table.
  final ValueChanged<String>? onFilter;

  /// Switches to a report tab (1 = النواقص, 2 = الصلاحية).
  final ValueChanged<int>? onOpenTab;
  const InventorySummary({
    super.key,
    required this.totals,
    this.showCost = true,
    this.onFilter,
    this.onOpenTab,
  });

  @override
  Widget build(BuildContext context) {
    String money(double v) => '${(v.isFinite ? v : 0).toStringAsFixed(2)} ج.م';
    Widget card(
      String title,
      String value,
      String help, {
      PillTone? tone,
      VoidCallback? onTap,
      String? hint,
    }) {
      return TapCard(
        onTap: onTap,
        hint: hint,
        radius: 10,
        child: Container(
          width: 230,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFCBD5E1), width: 1.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 22,
                  color: switch (tone) {
                    PillTone.bad => PillColors.badText,
                    PillTone.warn => PillColors.warnText,
                    _ => const Color(0xFF0F2942),
                  },
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                help,
                style: const TextStyle(
                  fontSize: 13.5,
                  color: Color(0xFF334155),
                ),
              ),
              if (onTap != null && hint != null) TapCardHint(hint),
            ],
          ),
        ),
      );
    }

    VoidCallback? filter(String value) =>
        onFilter == null ? null : () => onFilter!(value);
    VoidCallback? tab(int index) =>
        onOpenTab == null ? null : () => onOpenTab!(index);
    const showAvailable = 'اعرض المتاح';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          if (showCost)
            card(
              'إجمالي قيمة التكلفة',
              money(totals.costValue),
              totals.estimated > 0
                  ? 'تمن البضاعة اللي على الرف بسعر الشراء. منها ${totals.estimated} صنف تكلفته تقديرية.'
                  : 'تمن البضاعة اللي على الرف بسعر الشراء.',
              onTap: filter('in_stock'),
              hint: showAvailable,
            ),
          card(
            'إجمالي سعر البيع',
            money(totals.saleValue),
            'لو كل الرصيد المتاح اتباع بسعر الجمهور.',
            onTap: filter('in_stock'),
            hint: showAvailable,
          ),
          if (showCost)
            card(
              'متوسط هامش الربح',
              '${totals.avgMarginPct.toStringAsFixed(1)}%',
              'الفرق بين سعر البيع والتكلفة كنسبة من سعر البيع.',
              onTap: filter('in_stock'),
              hint: showAvailable,
            ),
          card(
            'أصناف متاحة للبيع',
            '${totals.sellable} من ${totals.items}',
            'أصناف ليها رصيد ومش منتهية الصلاحية.',
            onTap: filter('in_stock'),
            hint: showAvailable,
          ),
          card(
            'رصيد صفر / قارب على النفاد',
            '${totals.zeroStock} / ${totals.low}',
            'محتاجة تتطلب — شوف تقرير النواقص.',
            tone: totals.zeroStock > 0 ? PillTone.warn : null,
            onTap: tab(1),
            hint: 'افتح تقرير النواقص',
          ),
          card(
            'منتهي / صلاحية غير محددة',
            '${totals.expiredOnly} / ${totals.undated}',
            'المنتهي ممنوع بيعه. غير المحدد بيتباع بس محتاج مراجعة التاريخ.',
            tone: totals.expiredOnly > 0 ? PillTone.bad : null,
            onTap: tab(2),
            hint: 'افتح تقرير الصلاحية',
          ),
        ],
      ),
    );
  }
}
