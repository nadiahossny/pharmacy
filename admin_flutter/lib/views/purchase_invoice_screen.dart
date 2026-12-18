import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../core/supabase_service.dart';
import '../data/import_service.dart';
import '../data/ledger.dart';
import '../data/pharmacy_repository.dart';
import '../data/pharmacy_rules.dart';
import '../data/purchase_math.dart';
import '../data/catalog_search.dart';
import '../widgets/product_picker_dialog.dart';
import '../providers/app_provider.dart';
import '../services/receipt_service.dart';
import '../widgets/manual_entry_dialog.dart';

enum PurchaseItemCategory { regular, special, other }

/// Distributes [targetTotal] proportionally across [weights] using largest-remainder
/// so totals larger OR smaller than the calculated sum preserve every piastre.
List<int> distributePurchaseTotal(int targetTotal, List<int> weights) {
  if (targetTotal < 0 || weights.isEmpty) {
    throw ArgumentError('الإجمالي غير صحيح.');
  }
  final effective = weights.every((w) => w <= 0)
      ? List<int>.filled(weights.length, 1)
      : [for (final w in weights) max(0, w)];
  final sum = effective.fold<int>(0, (a, b) => a + b);
  final result = effective.map((w) => (targetTotal * w) ~/ sum).toList();
  final order = List<int>.generate(effective.length, (i) => i)
    ..sort(
      (a, b) => ((targetTotal * effective[b]) % sum).compareTo(
        (targetTotal * effective[a]) % sum,
      ),
    );
  var remainder = targetTotal - result.fold<int>(0, (a, b) => a + b);
  for (final i in order) {
    if (remainder-- <= 0) break;
    result[i]++;
  }
  return result;
}

class PurchaseInvoiceLineState {
  Product? product;
  final itemCtrl = TextEditingController();
  final boxesCtrl = TextEditingController(text: '1');
  final partsCtrl = TextEditingController(text: '0');
  final taxCtrl = TextEditingController(text: '0');

  /// Empty until known: a guessed discount silently corrupts stock cost.
  final discountCtrl = TextEditingController();
  final extraDiscountCtrl = TextEditingController(text: '0');
  final expiryCtrl = TextEditingController();
  final bonusCtrl = TextEditingController(text: '0');
  final batchCtrl = TextEditingController();

  /// Optional: the line net exactly as printed on the paper invoice (EGP).
  /// When filled it wins over the computed value.
  final netOverrideCtrl = TextEditingController();

  /// Set when this line comes from a saved invoice; keeps its stock batch.
  String? batchId;

  final itemFocus = FocusNode();
  final boxesFocus = FocusNode();
  final partsFocus = FocusNode();
  final taxFocus = FocusNode();
  final discountFocus = FocusNode();
  final extraDiscountFocus = FocusNode();
  final expiryFocus = FocusNode();
  final bonusFocus = FocusNode();
  final netOverrideFocus = FocusNode();

  PurchaseItemCategory category = PurchaseItemCategory.regular;

  /// Last non-zero tax used, so the taxable toggle can switch it back on.
  double _lastTax = 14;

  static String _fmt(num v) =>
      v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2);

  /// [lastDiscount]: base discount of the last purchase of this item
  /// (same supplier first). Wins over the catalog value; when both are
  /// missing the field stays empty and saving is blocked until it is typed.
  void selectProduct(Product p, {double? lastDiscount}) {
    product = p;
    itemCtrl.text = p.name;
    final rawCat = (p.data['pricing_category'] ?? p.data['category'] ?? '')
        .toString()
        .toLowerCase();
    if (rawCat.contains('special') || rawCat.contains('مستورد')) {
      setCategory(PurchaseItemCategory.special);
    } else if (rawCat.contains('other') || rawCat.contains('بدون')) {
      setCategory(PurchaseItemCategory.other);
    } else {
      setCategory(PurchaseItemCategory.regular);
    }
    // Catalog defaults; every field stays freely editable on the line.
    if (category != PurchaseItemCategory.other) {
      final known = lastDiscount ?? (p.discountPct > 0 ? p.discountPct : null);
      discountCtrl.text = known == null ? '' : _fmt(known);
    }
    if (p.extraDiscount > 0) extraDiscountCtrl.text = _fmt(p.extraDiscount);
    taxCtrl.text = _fmt(p.taxPct > 0 ? p.taxPct : 0);
  }

  void setCategory(PurchaseItemCategory next) {
    category = next;
    if (next == PurchaseItemCategory.special) {
      extraDiscountCtrl.text = '2';
    } else if (next == PurchaseItemCategory.other) {
      discountCtrl.text = '0';
      extraDiscountCtrl.text = '0';
    } else if (extraDiscountCtrl.text == '2') {
      extraDiscountCtrl.text = '0';
    }
  }

  static double _num(String raw) =>
      double.tryParse(
        raw
            .replaceAllMapped(
              RegExp('[٠-٩]'),
              (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
            )
            .replaceAll('٫', '.')
            .replaceAll(',', '')
            .trim(),
      ) ??
      0.0;

  int get boxes => max(0, _num(boxesCtrl.text).floor());
  int get parts => max(0, _num(partsCtrl.text).floor());
  int get bonus => max(0, _num(bonusCtrl.text).floor());
  double get taxPct => max(0.0, _num(taxCtrl.text));
  double get baseDiscountPct => max(0.0, _num(discountCtrl.text));

  /// True while an item is chosen but its base discount was never entered.
  bool get discountMissing =>
      product != null && discountCtrl.text.trim().isEmpty;
  double get extraDiscountPct => max(0.0, _num(extraDiscountCtrl.text));

  bool get taxable => taxPct > 0;
  void setTaxable(bool on) {
    if (on) {
      taxCtrl.text = _fmt(_lastTax);
    } else {
      if (taxPct > 0) _lastTax = taxPct;
      taxCtrl.text = '0';
    }
  }

  /// Manual line net in piastres, or null when the line is computed.
  int? get manualNetMinor {
    final raw = netOverrideCtrl.text.trim();
    if (raw.isEmpty) return null;
    final v = _num(raw);
    if (!v.isFinite || v < 0) return null;
    return (v * 100).round();
  }

  int get packUnits => product?.pack ?? 1;

  /// Total purchased sub-units (excluding bonus)
  int get purchasedBaseUnits => boxes * packUnits + parts;

  /// Boxes bought, counting loose parts as a fraction of a box.
  double get effectiveBoxes => boxes + parts / max(1, packUnits);

  /// Public price per box in EGP
  double get boxPublicPriceEgp {
    if (product == null) return 0.0;
    return product!.priceFor(product!.pack) / 100.0;
  }

  /// Net per box: public × (1 − base%) × (1 − extra%) × (1 + tax%).
  double get expectedBoxCostEgp => PurchaseMath.unitNet(
    publicPrice: boxPublicPriceEgp,
    baseDiscountPct: baseDiscountPct,
    extraDiscountPct: extraDiscountPct,
    taxPct: taxPct,
  );

  List<FocusNode> get orderedFocusNodes => [
    itemFocus,
    boxesFocus,
    partsFocus,
    taxFocus,
    discountFocus,
    extraDiscountFocus,
    expiryFocus,
    bonusFocus,
    netOverrideFocus,
  ];

  /// Computed line total (piastres) before any manual override.
  int get computedLineTotalMinor {
    if (product == null || purchasedBaseUnits <= 0) return 0;
    return (expectedBoxCostEgp * effectiveBoxes * 100.0).round();
  }

  /// Line total in piastres: the manual paper value when typed, else computed.
  int get expectedLineTotalMinor {
    if (product == null || purchasedBaseUnits <= 0) return 0;
    return manualNetMinor ?? computedLineTotalMinor;
  }

  /// Public value of the bought quantity (piastres), before any discount.
  int get grossLineMinor => product == null || purchasedBaseUnits <= 0
      ? 0
      : (boxPublicPriceEgp * effectiveBoxes * 100.0).round();

  /// Tax inside the line total (piastres).
  int get taxLineMinor {
    if (product == null || purchasedBaseUnits <= 0 || taxPct <= 0) return 0;
    if (manualNetMinor != null) {
      return PurchaseMath.taxInside(manualNetMinor!, taxPct);
    }
    final beforeTax =
        (PurchaseMath.unitBeforeTax(
                  publicPrice: boxPublicPriceEgp,
                  baseDiscountPct: baseDiscountPct,
                  extraDiscountPct: extraDiscountPct,
                ) *
                effectiveBoxes *
                100.0)
            .round();
    return max(0, expectedLineTotalMinor - beforeTax);
  }

  /// Discount given on this line (piastres): public value − net before tax.
  int get discountLineMinor =>
      max(0, grossLineMinor - (expectedLineTotalMinor - taxLineMinor));

  /// Cost per box after the free bonus boxes are counted in.
  double get netUnitCostAfterBonusEgp => PurchaseMath.netUnitCostAfterBonus(
    lineTotalMinor: expectedLineTotalMinor,
    boughtBoxes: effectiveBoxes,
    bonusBoxes: bonus.toDouble(),
  );

  /// Normalizes MM/YY, YYYY-MM, or YYYY-MM-DD (including Arabic digits) into YYYY-MM-DD
  String? normalizedExpiry() {
    final raw = expiryCtrl.text
        .replaceAllMapped(
          RegExp('[٠-٩]'),
          (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
        )
        .trim();
    if (raw.isEmpty) return null;
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) {
      return ImportService.date(raw);
    }
    final mmyy = RegExp(r'^(\d{1,2})[/\-](\d{2}|\d{4})$').firstMatch(raw);
    if (mmyy != null) {
      final month = int.parse(mmyy.group(1)!);
      var year = int.parse(mmyy.group(2)!);
      if (year < 100) year += 2000;
      if (month >= 1 && month <= 12) {
        final lastDay = DateTime(year, month + 1, 0).day;
        final formatted =
            '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';
        return ImportService.date(formatted);
      }
    }
    final yyyymm = RegExp(r'^(\d{4})[/\-](\d{1,2})$').firstMatch(raw);
    if (yyyymm != null) {
      final year = int.parse(yyyymm.group(1)!);
      final month = int.parse(yyyymm.group(2)!);
      if (month >= 1 && month <= 12) {
        final lastDay = DateTime(year, month + 1, 0).day;
        final formatted =
            '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';
        return ImportService.date(formatted);
      }
    }
    return ExpiryParser.parse(raw).iso;
  }

  void dispose() {
    for (final c in [
      itemCtrl,
      boxesCtrl,
      partsCtrl,
      taxCtrl,
      discountCtrl,
      extraDiscountCtrl,
      expiryCtrl,
      bonusCtrl,
      batchCtrl,
      netOverrideCtrl,
    ]) {
      c.dispose();
    }
    for (final f in orderedFocusNodes) {
      f.dispose();
    }
  }
}

class PurchaseInvoiceScreen extends StatefulWidget {
  /// A saved purchase draft to continue (header + lines are loaded).
  final Json? initialDraft;

  /// A posted purchase invoice to edit: saving updates the same invoice,
  /// stock batches and the supplier balance.
  final Json? existingInvoice;
  const PurchaseInvoiceScreen({
    super.key,
    this.initialDraft,
    this.existingInvoice,
  });

  @override
  State<PurchaseInvoiceScreen> createState() => _PurchaseInvoiceScreenState();
}

class _PurchaseInvoiceScreenState extends State<PurchaseInvoiceScreen> {
  // Lines are wider than a tablet; a visible scrollbar shows there is more.
  final linesScroll = ScrollController();
  final invoiceNumberCtrl = TextEditingController();
  late final TextEditingController invoiceDateCtrl;
  final supplierCtrl = TextEditingController();
  final finalOverrideCtrl = TextEditingController();
  final paidCtrl = TextEditingController(text: '0');

  final invoiceNumberFocus = FocusNode();
  final invoiceDateFocus = FocusNode();
  final supplierFocus = FocusNode();
  final finalOverrideFocus = FocusNode();
  final completeBtnFocus = FocusNode();

  String? selectedSupplierId;
  String? _invoiceId;
  final List<PurchaseInvoiceLineState> lines = [];
  bool busy = false;
  bool _prompting = false;
  String? errorMessage;
  String? successMessage;
  int activeRowIndex = 0;

  static const supplierPresets = <Map<String, String>>[
    {
      'key': 'F1',
      'code': 'PO',
      'name': 'PharmaOverseas - فارما أوفرسيز',
      'match': 'pharma',
    },
    {
      'key': 'F2',
      'code': 'IS',
      'name': 'Ibn Sina Pharma - ابن سينا فارما',
      'match': 'ibn',
    },
    {
      'key': 'F3',
      'code': 'UC',
      'name': 'United Co. - المتحدة للصيادلة',
      'match': 'united',
    },
    {
      'key': 'F4',
      'code': 'MP',
      'name': 'Multipharma - مالتي فارما',
      'match': 'multi',
    },
  ];

  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  PharmacyRepository get repo => context.read<SessionController>().repository!;

  bool get editing => widget.existingInvoice != null;

  @override
  void initState() {
    super.initState();
    final source = widget.existingInvoice ?? widget.initialDraft;
    _invoiceId = source?['id'] as String?;
    final now = DateTime.now().toIso8601String().substring(0, 10);
    invoiceDateCtrl = TextEditingController(
      text: '${source?['invoice_date'] ?? now}',
    );
    if (source != null) {
      _loadDocument(source);
    }
    if (lines.isEmpty) lines.add(PurchaseInvoiceLineState());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) invoiceNumberFocus.requestFocus();
    });
  }

  /// Fills the header and lines from a saved draft or posted invoice.
  void _loadDocument(Json d) {
    final repo = context.read<SessionController>().repository;
    invoiceNumberCtrl.text = '${d['reference'] ?? ''}';
    selectedSupplierId = d['party_id'] as String?;
    final supplier = repo?.suppliers
        .where((s) => s['id'] == selectedSupplierId)
        .firstOrNull;
    supplierCtrl.text = '${supplier?['name'] ?? d['supplier_name'] ?? ''}';
    final paid = d['paid_minor'] as int? ?? 0;
    paidCtrl.text = paid == 0 ? '0' : (paid / 100).toStringAsFixed(2);
    String fmt(num? v) => v == null
        ? '0'
        : v == v.roundToDouble()
        ? '${v.round()}'
        : v.toStringAsFixed(2);
    for (final raw in (d['lines'] as List? ?? const [])) {
      final l = Map<String, dynamic>.from(raw as Map);
      final product = repo?.productIndex['${l['product_id']}'];
      if (product == null) continue;
      final line = PurchaseInvoiceLineState()..selectProduct(product);
      final unit = l['unit_size'] as int? ?? 1;
      final qty = l['quantity'] as int? ?? 0;
      final pack = max(1, product.pack);
      final boughtBase = qty * unit;
      line.boxesCtrl.text = '${l['qty_boxes'] ?? boughtBase ~/ pack}';
      line.partsCtrl.text = '${l['qty_parts'] ?? boughtBase % pack}';
      line.bonusCtrl.text =
          '${l['bonus_boxes'] ?? ((l['bonus'] as int? ?? 0) ~/ pack)}';
      line.taxCtrl.text = fmt(l['tax_pct'] as num? ?? 0);
      line.discountCtrl.text = fmt(
        l['base_discount_pct'] as num? ?? l['discount_pct'] as num? ?? 0,
      );
      line.extraDiscountCtrl.text = fmt(l['extra_discount_pct'] as num? ?? 0);
      line.expiryCtrl.text = '${l['expiry_date'] ?? ''}';
      line.batchCtrl.text = '${l['batch_number'] ?? ''}';
      line.batchId = l['batch_id'] as String?;
      // Keep the saved line value exactly (it may have been matched to paper).
      final saved =
          l['net_minor'] as int? ??
          (qty * (l['unit_price_minor'] as int? ?? 0) -
              (l['discount_minor'] as int? ?? 0));
      if (saved != line.computedLineTotalMinor) {
        line.netOverrideCtrl.text = (saved / 100).toStringAsFixed(2);
      }
      lines.add(line);
    }
  }

  @override
  void dispose() {
    linesScroll.dispose();
    for (final c in [
      invoiceNumberCtrl,
      invoiceDateCtrl,
      supplierCtrl,
      finalOverrideCtrl,
      paidCtrl,
    ]) {
      c.dispose();
    }
    for (final f in [
      invoiceNumberFocus,
      invoiceDateFocus,
      supplierFocus,
      finalOverrideFocus,
      completeBtnFocus,
    ]) {
      f.dispose();
    }
    for (final l in lines) {
      l.dispose();
    }
    super.dispose();
  }

  String _cleanNum(String raw) => raw
      .replaceAllMapped(
        RegExp('[٠-٩]'),
        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
      )
      .replaceAll('٫', '.')
      .replaceAll(',', '')
      .trim();

  int get calculatedTotalMinor => lines
      .where((l) => l.product != null && l.purchasedBaseUnits > 0)
      .fold(0, (sum, l) => sum + l.expectedLineTotalMinor);

  int get effectiveTotalMinor {
    final raw = _cleanNum(finalOverrideCtrl.text);
    if (raw.isEmpty) return calculatedTotalMinor;
    final parsed = num.tryParse(raw);
    if (parsed == null || !parsed.isFinite || parsed < 0) {
      return calculatedTotalMinor;
    }
    return (parsed * 100).round();
  }

  int get varianceMinor => effectiveTotalMinor - calculatedTotalMinor;

  Iterable<PurchaseInvoiceLineState> get _validLines =>
      lines.where((l) => l.product != null && l.purchasedBaseUnits > 0);
  int get subtotalMinor => _validLines.fold(0, (n, l) => n + l.grossLineMinor);
  int get discountTotalMinor =>
      _validLines.fold(0, (n, l) => n + l.discountLineMinor);
  int get taxTotalMinor => _validLines.fold(0, (n, l) => n + l.taxLineMinor);

  Future<void> applySupplierShortcut(Map<String, String> preset) async {
    final existing = repo.suppliers.where((s) {
      final n = normalize(s['name'] as String? ?? '');
      return n.contains(preset['match']!) ||
          n.contains(normalize(preset['name']!));
    }).firstOrNull;

    if (existing != null) {
      setState(() {
        selectedSupplierId = existing['id'] as String;
        supplierCtrl.text = existing['name'] as String;
      });
    } else if (repo.owner) {
      final newId = repo.uuid();
      await repo.saveSupplier({
        'id': newId,
        'name': preset['name']!,
        'phone': '',
        'representative': preset['code']!,
      });
      if (!mounted) return;
      setState(() {
        selectedSupplierId = newId;
        supplierCtrl.text = preset['name']!;
      });
    } else {
      setState(() {
        supplierCtrl.text = preset['name']!;
      });
    }
    if (lines.isNotEmpty) {
      lines.first.itemFocus.requestFocus();
    }
  }

  /// Typing in the supplier box links the invoice only to a supplier whose
  /// name matches exactly; any other text clears the old link at once, so a
  /// new warehouse name never ends up on the previously picked account.
  void matchTypedSupplier(String value) {
    final norm = normalize(value.trim());
    final match = norm.isEmpty
        ? null
        : repo.suppliers
              .where((s) => normalize('${s['name'] ?? ''}'.trim()) == norm)
              .firstOrNull;
    selectedSupplierId = match?['id'] as String?;
  }

  Future<void> pickInvoiceDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate:
          DateTime.tryParse(_cleanNum(invoiceDateCtrl.text)) ?? DateTime.now(),
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked != null && mounted) {
      setState(
        () => invoiceDateCtrl.text = picked.toIso8601String().substring(0, 10),
      );
    }
  }

  void focusCell(int rowIndex, int colIndex) {
    if (rowIndex < 0 || rowIndex >= lines.length) return;
    setState(() => activeRowIndex = rowIndex);
    final nodes = lines[rowIndex].orderedFocusNodes;
    if (colIndex >= 0 && colIndex < nodes.length) {
      nodes[colIndex].requestFocus();
    }
  }

  /// Picks [p] for [row], pre-filling the last real purchase discount.
  void _choose(PurchaseInvoiceLineState row, Product p) => row.selectProduct(
    p,
    lastDiscount: PurchaseMath.lastBaseDiscount(
      repo.documents,
      p.id,
      supplierId: selectedSupplierId,
    ),
  );

  void onCellSubmitted(int rowIndex, int colIndex) {
    final row = lines[rowIndex];

    // If pressing Enter on an empty Item Name on row > 0, jump to Final Value Override
    if (colIndex == 0 &&
        row.itemCtrl.text.trim().isEmpty &&
        row.product == null) {
      if (lines.any((l) => l.product != null)) {
        finalOverrideFocus.requestFocus();
        return;
      }
    }

    // Auto-match product when leaving itemName column. An exact barcode wins;
    // several items sharing one barcode open a picker instead of a guess.
    if (colIndex == 0 &&
        row.product == null &&
        row.itemCtrl.text.trim().isNotEmpty) {
      final q = row.itemCtrl.text.trim();
      final hits = activeBarcodeMatches(repo.products, q);
      if (hits.length > 1) {
        showBarcodeProductPicker(
          context,
          hits,
          barcode: q,
          arabic: context.read<AppProvider>().isArabic,
        ).then((picked) {
          if (picked == null || !mounted) return;
          setState(() => _choose(row, picked));
          focusCell(rowIndex, 1);
        });
        return;
      }
      final matched =
          hits.firstOrNull ??
          repo.products.where((p) => p.isActive && p.matches(q)).firstOrNull;
      if (matched != null) {
        setState(() => _choose(row, matched));
      }
    }

    if (colIndex < row.orderedFocusNodes.length - 1) {
      focusCell(rowIndex, colIndex + 1);
    } else {
      // At end of line (Bonus units -> Enter): create or move to next row
      if (rowIndex == lines.length - 1) {
        final nextLine = PurchaseInvoiceLineState();
        setState(() {
          lines.add(nextLine);
          activeRowIndex = lines.length - 1;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) nextLine.itemFocus.requestFocus();
        });
      } else {
        focusCell(rowIndex + 1, 0);
      }
    }
  }

  /// Distributes [targetTotal] proportionally across [weights] using largest-remainder
  /// so totals larger OR smaller than the calculated sum preserve every piastre.
  static List<int> distributeTotal(int targetTotal, List<int> weights) =>
      distributePurchaseTotal(targetTotal, weights);

  /// Builds ledger-compatible lines where manual override totals are reconciled
  /// to exact piastres across lines without violating Supabase's strict check constraints.
  List<Json> buildLedgerLines(String reference, {int? targetTotalMinor}) {
    final validLines = lines
        .where((l) => l.product != null && l.purchasedBaseUnits > 0)
        .toList();
    if (validLines.isEmpty) {
      throw ArgumentError(
        editing
            ? t(
                'مينفعش تحفظ فاتورة فاضية. لو عايز تلغيها استخدم زرار «إلغاء / حذف الفاتورة بالكامل».',
                'An invoice cannot be saved empty. Use “Cancel / delete whole invoice” instead.',
              )
            : t(
                'أضف صنف واحد على الأقل بكمية أكبر من صفر.',
                'Add at least one valid product line.',
              ),
      );
    }

    final expectedTotals = validLines
        .map((l) => l.expectedLineTotalMinor)
        .toList();
    final targetTotal = targetTotalMinor ?? effectiveTotalMinor;

    // Distribute targetTotal proportionally across lines using largest-remainder
    // (supports override totals both above and below the calculated sum).
    final allocatedTargets = distributeTotal(targetTotal, expectedTotals);

    final today = repo.clock().toIso8601String().substring(0, 10);
    final result = <Json>[];
    for (var i = 0; i < validLines.length; i++) {
      final l = validLines[i];
      final p = l.product!;
      if (l.discountMissing) {
        throw ArgumentError(
          t(
            'اكتب خصم الشركة للصنف ${p.name} (أول مرة يتشرى، مفيش خصم سابق). لو مفيش خصم اكتب 0.',
            'Enter the base discount for ${p.name} (never bought before). Type 0 if none.',
          ),
        );
      }
      final expiry = l.normalizedExpiry();
      if (expiry == null ||
          (l.batchId == null && expiry.compareTo(today) < 0)) {
        throw ArgumentError(
          t(
            'تاريخ صلاحية ساري مطلوب للصنف ${p.name} (مثال: 12/28 أو 2028-12-31).',
            'Valid non-expired expiry date required for ${p.name} (e.g. 12/28 or 2028-12-31).',
          ),
        );
      }

      // If parts == 0, record in packs; otherwise record in base units (unit_size = 1)
      final usePackUnit = l.parts == 0;
      final unitSize = usePackUnit ? p.pack : 1;
      final quantity = usePackUnit ? l.boxes : l.purchasedBaseUnits;
      final bonusBaseUnits = l.bonus * p.pack;

      final lineTargetMinor = allocatedTargets[i];
      // Ensure unitPriceMinor * quantity >= lineTargetMinor so discount_minor is nonnegative
      final unitPriceMinor = max(
        1,
        (lineTargetMinor + quantity - 1) ~/ quantity,
      );
      final grossMinor = unitPriceMinor * quantity;
      final discountMinor = max(0, grossMinor - lineTargetMinor);

      final batchCode = l.batchCtrl.text.trim().isNotEmpty
          ? l.batchCtrl.text.trim()
          : 'INV-${reference.replaceAll(RegExp(r'\s+'), '')}-${i + 1}';

      result.add({
        'product_id': p.id,
        'name': p.name,
        'quantity': quantity,
        'unit_size': unitSize,
        'bonus': bonusBaseUnits,
        'unit_price_minor': unitPriceMinor,
        'discount_minor': discountMinor,
        'batch_number': batchCode,
        'expiry_date': expiry,
        // Extra metadata for audit/reporting
        'category': l.category.name,
        'qty_boxes': l.boxes,
        'qty_parts': l.parts,
        'bonus_boxes': l.bonus,
        'tax_pct': l.taxPct,
        'base_discount_pct': l.baseDiscountPct,
        'extra_discount_pct': l.extraDiscountPct,
        'expected_line_minor': l.expectedLineTotalMinor,
        'computed_line_minor': l.computedLineTotalMinor,
        'manual_net': l.manualNetMinor != null,
        'tax_minor': PurchaseMath.taxInside(lineTargetMinor, l.taxPct),
        'net_unit_cost_after_bonus_minor': (l.netUnitCostAfterBonusEgp * 100)
            .round(),
        'batch_id': ?l.batchId,
      });
    }
    return result;
  }

  Future<String> ensureSupplierId() async {
    if (selectedSupplierId != null &&
        repo.suppliers.any((s) => s['id'] == selectedSupplierId)) {
      return selectedSupplierId!;
    }
    final typed = supplierCtrl.text.trim();
    if (typed.isEmpty) {
      throw ArgumentError(
        t(
          'اختر المورد أو اضغط F1 / F2.',
          'Select a supplier or press F1 / F2.',
        ),
      );
    }
    final match = repo.suppliers
        .where((s) => normalize(s['name'] as String? ?? '') == normalize(typed))
        .firstOrNull;
    if (match != null) return match['id'] as String;

    final newId = repo.uuid();
    await repo.saveSupplier({
      'id': newId,
      'name': typed,
      'phone': '',
      'representative': '',
    });
    selectedSupplierId = newId;
    return newId;
  }

  Future<Json?> saveInvoice({required bool postPhysicalReceipt}) async {
    if (busy) return null;
    setState(() {
      busy = true;
      errorMessage = null;
      successMessage = null;
    });
    try {
      final reference = invoiceNumberCtrl.text.trim();
      if (reference.isEmpty) {
        throw ArgumentError(
          t('رقم الفاتورة مطلوب.', 'Invoice number is required.'),
        );
      }
      final date = ImportService.date(_cleanNum(invoiceDateCtrl.text));
      if (date == null) {
        throw ArgumentError(
          t('تاريخ الفاتورة غير صحيح (YYYY-MM-DD).', 'Invalid invoice date.'),
        );
      }
      final overrideRaw = _cleanNum(finalOverrideCtrl.text);
      late final int targetTotalMinor;
      if (overrideRaw.isEmpty) {
        targetTotalMinor = calculatedTotalMinor;
      } else {
        final parsed = num.tryParse(overrideRaw);
        if (parsed == null) {
          throw ArgumentError('إجمالي الفاتورة الورقية مش رقم صحيح.');
        }
        targetTotalMinor = piastres(parsed);
      }
      final paidRaw = _cleanNum(paidCtrl.text);
      late final int paidMinor;
      if (paidRaw.isEmpty) {
        paidMinor = 0;
      } else {
        final parsedPaid = num.tryParse(paidRaw);
        if (parsedPaid == null) {
          throw ArgumentError('المبلغ المدفوع مش رقم صحيح.');
        }
        paidMinor = piastres(parsedPaid);
      }
      final supplierId = await ensureSupplierId();
      final ledgerLines = buildLedgerLines(
        reference,
        targetTotalMinor: targetTotalMinor,
      );

      final id = (_invoiceId ??= repo.uuid());
      final payload = <String, dynamic>{
        'id': id,
        'type': 'purchase',
        'party_id': supplierId,
        'supplier_name': supplierCtrl.text.trim(),
        'reference': reference,
        'invoice_number': reference,
        'invoice_date': date,
        'operation_type': 'مشتريات',
        'printed_total_minor': targetTotalMinor,
        'tax_total_minor': ledgerLines.fold<int>(
          0,
          (n, l) => n + (l['tax_minor'] as int? ?? 0),
        ),
        'subtotal_minor': subtotalMinor,
        'line_discount_total_minor': discountTotalMinor,
        'calculated_total_minor': calculatedTotalMinor,
        'final_override_minor': overrideRaw.isEmpty ? null : targetTotalMinor,
        'variance_minor': targetTotalMinor - calculatedTotalMinor,
        'discount_minor': 0,
        'paid_minor': paidMinor,
        'lines': ledgerLines,
        'at': DateTime.now().toUtc().toIso8601String(),
      };

      if (editing) {
        await repo.updatePurchase(id, payload);
        setState(() {
          successMessage = t(
            'اتحفظ تعديل الفاتورة، واتعدل المخزون ورصيد المورد.',
            'Invoice updated; stock and supplier balance adjusted.',
          );
        });
      } else if (postPhysicalReceipt && repo.counter && repo.owner) {
        final draft = widget.initialDraft;
        if (draft != null) {
          // A draft keeps its own record; the posted invoice gets its own id.
          payload['id'] = repo.fulfillmentId(draft['id'] as String);
          payload['draft_id'] = draft['id'];
          await repo.receivePurchase(payload);
          await repo.markDraftReceived(draft);
        } else {
          await repo.receivePurchase(payload);
        }
        setState(() {
          successMessage = t(
            'اتحفظت الفاتورة واتحدث المخزون ورصيد المورد.',
            'Purchase invoice posted and inventory updated offline-first.',
          );
        });
      } else {
        await repo.saveDraft({...payload, 'confirmed': true});
        setState(() {
          successMessage = t(
            'تم حفظ الفاتورة كمسودة مشتريات جاهزة للاستلام على جهاز الكاشير.',
            'Saved as confirmed purchase draft ready for counter receipt.',
          );
        });
      }
      return payload;
    } catch (e) {
      setState(() => errorMessage = userErrorText(e));
      return null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> printPaperReceipt(Json savedDoc) async {
    final app = context.read<AppProvider>();
    final orderLike = SupabaseService.instance.orderFromDocument({
      'id': savedDoc['id'],
      'customer_name':
          '${t('مورد', 'Supplier')}: ${savedDoc['supplier_name'] ?? supplierCtrl.text}',
      'customer_phone':
          '${t('فاتورة رقم', 'Invoice #')}: ${savedDoc['reference']}',
      'at': savedDoc['at'],
      'total_minor': effectiveTotalMinor,
      'delivery_minor': 0,
      'discount_minor': 0,
      'paid_minor': savedDoc['paid_minor'] ?? 0,
      'method': 'cash',
      'lines': (savedDoc['lines'] as List)
          .map(
            (l) => {
              ...l as Map,
              'net_minor':
                  (l['quantity'] as int) * (l['unit_price_minor'] as int) -
                  (l['discount_minor'] as int? ?? 0),
              'invoice_discount_minor': 0,
            },
          )
          .toList(),
    });
    await ReceiptService.printOrderReceipt(
      order: orderLike,
      pharmacyName: app.pharmacyName,
      pharmacyPhone: app.pharmacyPhone,
      pharmacyAddress: app.pharmacyAddress,
      currency: app.currency,
      paperWidth: app.receiptWidth,
    );
  }

  Future<void> showSummaryTableDialog(Json savedDoc) async {
    final docLines = (savedDoc['lines'] as List).cast<Json>();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          t(
            'ملخص فاتورة مشتريات #${savedDoc['reference']}',
            'Purchase Invoice Summary #${savedDoc['reference']}',
          ),
        ),
        content: SizedBox(
          width: 780,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${t('المورد', 'Supplier')}: ${savedDoc['supplier_name'] ?? supplierCtrl.text}   |   '
                  '${t('التاريخ', 'Date')}: ${savedDoc['invoice_date']}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                DataTable(
                  columns: [
                    DataColumn(label: Text(t('الصنف', 'Item'))),
                    DataColumn(label: Text(t('علب', 'Boxes'))),
                    DataColumn(label: Text(t('أجزاء', 'Parts'))),
                    DataColumn(label: Text(t('بونص', 'Bonus'))),
                    DataColumn(label: Text(t('الصلاحية', 'Expiry'))),
                    DataColumn(label: Text(t('الصافي', 'Net (EGP)'))),
                  ],
                  rows: [
                    for (final l in docLines)
                      DataRow(
                        cells: [
                          DataCell(Text('${l['name'] ?? ''}')),
                          DataCell(Text('${l['qty_boxes'] ?? l['quantity']}')),
                          DataCell(Text('${l['qty_parts'] ?? 0}')),
                          DataCell(Text('${l['bonus_boxes'] ?? 0}')),
                          DataCell(Text('${l['expiry_date'] ?? ''}')),
                          DataCell(
                            Text(
                              (((l['quantity'] as int) *
                                              (l['unit_price_minor'] as int) -
                                          (l['discount_minor'] as int? ?? 0)) /
                                      100.0)
                                  .toStringAsFixed(2),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                const Divider(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${t('إجمالي النظام المحسوب', 'System Calculated')}: ${(calculatedTotalMinor / 100).toStringAsFixed(2)} ج.م',
                    ),
                    Text(
                      '${t('فروق التقريب', 'Variance')}: ${(varianceMinor / 100).toStringAsFixed(2)} ج.م',
                    ),
                    Text(
                      '${t('الإجمالي النهائي المعتمد', 'Final Approved Total')}: ${(effectiveTotalMinor / 100).toStringAsFixed(2)} ج.م',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('إغلاق', 'Close')),
          ),
        ],
      ),
    );
  }

  Future<void> promptCompletionActions() async {
    if (busy || _prompting) return;
    _prompting = true;
    try {
      final canPostPhysical = repo.counter && repo.owner;
      var popped = false;
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) {
          void close(String? v) {
            if (popped) return;
            popped = true;
            Navigator.pop(ctx, v);
          }

          return AlertDialog(
            title: Text(
              t('إنهاء فاتورة المشتريات', 'Complete Purchase Invoice'),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${t('إجمالي النظام المحسوب', 'System Calculated Total')}: ${(calculatedTotalMinor / 100).toStringAsFixed(2)} ج.م',
                ),
                const SizedBox(height: 4),
                Text(
                  '${t('الإجمالي النهائي المعتمد (بعد التعديل اليدوي)', 'Effective Final Total (Manual Override)')}: ${(effectiveTotalMinor / 100).toStringAsFixed(2)} ج.م',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                if (varianceMinor != 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${t('فرق تقريب المورد', 'Supplier Rounding Variance')}: ${(varianceMinor / 100).toStringAsFixed(2)} ج.م',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => close(null),
                child: Text(t('رجوع للتعديل (Esc)', 'Back (Esc)')),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.table_chart_outlined),
                onPressed: () => close('table'),
                label: Text(
                  t('حفظ وعرض جدول الملخص', 'Save & View Summary Table'),
                ),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.print_outlined),
                onPressed: () => close('print'),
                label: Text(t('حفظ وطباعة إيصال', 'Save & Print Receipt')),
              ),
              FilledButton.icon(
                autofocus: true,
                icon: const Icon(Icons.check_circle_outline),
                onPressed: () => close('save'),
                label: Text(
                  editing
                      ? t('حفظ التعديل (Enter)', 'Save changes (Enter)')
                      : canPostPhysical
                      ? t(
                          'حفظ وتحديث المخزون (Enter)',
                          'Save & Update Stock (Enter)',
                        )
                      : t('حفظ المسودة (Enter)', 'Save Draft (Enter)'),
                ),
              ),
            ],
          );
        },
      );

      if (action == null || !mounted) return;
      final savedDoc = await saveInvoice(postPhysicalReceipt: canPostPhysical);
      if (savedDoc == null || !mounted) return;

      if (action == 'print') {
        await printPaperReceipt(savedDoc);
      } else if (action == 'table') {
        await showSummaryTableDialog(savedDoc);
      }
      if (editing && mounted) {
        // The saved invoice now has new batch ids; close so a second save
        // can never post the same added lines twice.
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(successMessage ?? '')));
        Navigator.of(context).maybePop();
      }
    } finally {
      _prompting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeLine = (activeRowIndex >= 0 && activeRowIndex < lines.length)
        ? lines[activeRowIndex]
        : null;
    final searchQuery = activeLine?.itemCtrl.text.trim() ?? '';
    final productSuggestions = searchQuery.isEmpty
        ? <Product>[]
        : repo.products.where((p) => p.matches(searchQuery)).take(6).toList();

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f1): () =>
            applySupplierShortcut(supplierPresets[0]),
        const SingleActivator(LogicalKeyboardKey.f2): () =>
            applySupplierShortcut(supplierPresets[1]),
        const SingleActivator(LogicalKeyboardKey.f3): () =>
            applySupplierShortcut(supplierPresets[2]),
        const SingleActivator(LogicalKeyboardKey.f4): () =>
            applySupplierShortcut(supplierPresets[3]),
      },
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top Shortcut Banner
            Card(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.keyboard_alt_outlined, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          t(
                            'فاتورة مشتريات — اتنقل بين الخانات بـ Enter',
                            'Fast Purchase Invoice (Ctrl+B) — Press Enter to advance fields',
                          ),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final preset in supplierPresets)
                          ActionChip(
                            label: Text('${preset['key']}: ${preset['name']}'),
                            onPressed: () => applySupplierShortcut(preset),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            if (errorMessage != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    errorMessage!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              ),
            if (successMessage != null)
              Card(
                color: Colors.green.shade100,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    successMessage!,
                    style: TextStyle(
                      color: Colors.green.shade900,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),

            // 1. HEADER FLOW: Invoice Number -> Enter -> Date -> Enter -> Supplier Name
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: 220,
                      child: TextField(
                        key: const ValueKey('purchase-ref-input'),
                        controller: invoiceNumberCtrl,
                        focusNode: invoiceNumberFocus,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: t(
                            '١. رقم الفاتورة (Enter)',
                            '1. Invoice Number (Enter)',
                          ),
                          prefixIcon: const Icon(Icons.receipt_long_outlined),
                        ),
                        onSubmitted: (_) => invoiceDateFocus.requestFocus(),
                      ),
                    ),
                    SizedBox(
                      width: 200,
                      child: TextField(
                        key: const ValueKey('purchase-date-input'),
                        controller: invoiceDateCtrl,
                        focusNode: invoiceDateFocus,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: t(
                            '٢. التاريخ YYYY-MM-DD',
                            '2. Date YYYY-MM-DD',
                          ),
                          prefixIcon: const Icon(Icons.calendar_today_outlined),
                          suffixIcon: IconButton(
                            key: const ValueKey('purchase-date-picker'),
                            tooltip: t(
                              'اختار من التقويم',
                              'Pick from calendar',
                            ),
                            icon: const Icon(Icons.calendar_month_outlined),
                            onPressed: pickInvoiceDate,
                          ),
                        ),
                        onSubmitted: (_) => supplierFocus.requestFocus(),
                      ),
                    ),
                    SizedBox(
                      width: 340,
                      child: RawAutocomplete<Json>(
                        textEditingController: supplierCtrl,
                        focusNode: supplierFocus,
                        displayStringForOption: (s) => '${s['name'] ?? ''}',
                        optionsBuilder: (value) {
                          final q = normalize(value.text.trim());
                          if (q.isEmpty) return const <Json>[];
                          return repo.suppliers
                              .where(
                                (s) =>
                                    normalize('${s['name'] ?? ''}').contains(q),
                              )
                              .take(8);
                        },
                        onSelected: (s) {
                          setState(() {
                            selectedSupplierId = s['id'] as String;
                            supplierCtrl.text = '${s['name'] ?? ''}';
                          });
                          focusCell(0, 0);
                        },
                        optionsViewBuilder: (ctx, onSelected, options) => Align(
                          alignment: AlignmentDirectional.topStart,
                          child: Material(
                            elevation: 4,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: 340,
                                maxHeight: 260,
                              ),
                              child: ListView(
                                shrinkWrap: true,
                                children: [
                                  for (final o in options)
                                    ListTile(
                                      dense: true,
                                      leading: const Icon(
                                        Icons.local_shipping_outlined,
                                        size: 18,
                                      ),
                                      title: Text('${o['name'] ?? ''}'),
                                      onTap: () => onSelected(o),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        fieldViewBuilder: (ctx, ctrl, focus, onSubmit) => TextField(
                          key: const ValueKey('purchase-supplier-input'),
                          controller: ctrl,
                          focusNode: focus,
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                            labelText: t(
                              '٣. المورد / المخزن (اكتب أو اختار، أو F1–F4)',
                              '3. Supplier / warehouse (type, pick, or F1–F4)',
                            ),
                            helperText: supplierCtrl.text.trim().isEmpty
                                ? null
                                : selectedSupplierId != null
                                ? t('مورد مسجّل', 'Registered supplier')
                                : t(
                                    'اسم جديد: هيتسجل كمورد جديد عند الحفظ',
                                    'New name: saved as a new supplier',
                                  ),
                            prefixIcon: const Icon(
                              Icons.local_shipping_outlined,
                            ),
                          ),
                          onChanged: (v) =>
                              setState(() => matchTypedSupplier(v)),
                          onSubmitted: (val) {
                            matchTypedSupplier(val);
                            focusCell(0, 0);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Product quick-match bar for the active row
            if (activeLine != null &&
                activeLine.product == null &&
                searchQuery.isNotEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        t('اختر الصنف المطابق:', 'Matching products:'),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      for (final p in productSuggestions)
                        ActionChip(
                          avatar: const Icon(
                            Icons.medication_outlined,
                            size: 16,
                          ),
                          label: Text(
                            '${p.name} (${(p.priceFor(p.pack) / 100).toStringAsFixed(2)} ج.م · ${p.pack}u)',
                          ),
                          onPressed: () {
                            setState(() => _choose(activeLine, p));
                            focusCell(activeRowIndex, 1);
                          },
                        ),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.add, size: 16),
                        label: Text(t('تعريف صنف جديد', 'Define new product')),
                        onPressed: () async {
                          final created = await showManualEntry(
                            context,
                            query: searchQuery,
                          );
                          if (created != null && mounted) {
                            final p = repo.products
                                .where((x) => x.id == created.id)
                                .firstOrNull;
                            if (p != null) {
                              setState(() => _choose(activeLine, p));
                              focusCell(activeRowIndex, 1);
                            }
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),

            // 2. LINE ITEMS TABLE
            Card(
              child: Scrollbar(
                controller: linesScroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: linesScroll,
                  scrollDirection: Axis.horizontal,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            _headerCell(t('الصنف', 'Item Name'), 220),
                            _headerCell(t('النوع', 'Category'), 140),
                            _headerCell(t('علب', 'Boxes'), 85),
                            _headerCell(t('أجزاء (شرايط/وحدات)', 'Parts'), 85),
                            _headerCell(t('خاضع للضريبة', 'Taxable'), 70),
                            _headerCell(t('ضريبة %', 'Tax %'), 85),
                            _headerCell(t('خصم %', 'Disc %'), 85),
                            _headerCell(t('إضافي %', 'Extra %'), 85),
                            _headerCell(t('الصلاحية (شهر/سنة)', 'Expiry'), 120),
                            _headerCell(t('بونص (علب)', 'Bonus'), 85),
                            _headerCell(t('سعر الجمهور', 'Public'), 95),
                            _headerCell(
                              t('صافي يدوي (اختياري)', 'Manual net'),
                              110,
                            ),
                            _headerCell(t('صافي السطر', 'Line net'), 105),
                            _headerCell(
                              t(
                                'تكلفة العلبة بعد البونص',
                                'Box cost after bonus',
                              ),
                              115,
                            ),
                            const SizedBox(width: 40),
                          ],
                        ),
                        const Divider(),
                        for (var i = 0; i < lines.length; i++) _buildLineRow(i),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: () {
                            setState(() {
                              lines.add(PurchaseInvoiceLineState());
                              activeRowIndex = lines.length - 1;
                            });
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              focusCell(lines.length - 1, 0);
                            });
                          },
                          icon: const Icon(Icons.add),
                          label: Text(
                            t(
                              'إضافة سطر جديد (أو اضغط Enter في آخر خانة)',
                              'Add row (or press Enter in the last field)',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),

            // 3. FINANCIAL LOGIC & "FINAL VALUE OVERRIDE" FOOTER
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  spacing: 24,
                  runSpacing: 16,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Wrap(
                      spacing: 24,
                      runSpacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _footerFigure(
                          t(
                            'الإجمالي قبل الخصم (سعر الجمهور)',
                            'Subtotal (public)',
                          ),
                          subtotalMinor,
                        ),
                        _footerFigure(
                          t('إجمالي الخصم', 'Total discount'),
                          discountTotalMinor,
                        ),
                        _footerFigure(
                          t('إجمالي الضريبة', 'Total tax'),
                          taxTotalMinor,
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t('صافي الفاتورة', 'Net total'),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            Text(
                              '${(calculatedTotalMinor / 100).toStringAsFixed(2)} ج.م',
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        SizedBox(
                          width: 260,
                          child: TextField(
                            key: const ValueKey('purchase-paper-total'),
                            controller: finalOverrideCtrl,
                            focusNode: finalOverrideFocus,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: t(
                                'إجمالي الفاتورة الورقية (لو مختلف)',
                                'تعديل الإجمالي النهائي (إجمالي الورقة ج.م)',
                              ),
                              hintText: (calculatedTotalMinor / 100)
                                  .toStringAsFixed(2),
                              prefixIcon: const Icon(Icons.edit_note),
                              border: const OutlineInputBorder(),
                            ),
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) => promptCompletionActions(),
                          ),
                        ),
                        SizedBox(
                          width: 160,
                          child: TextField(
                            key: const ValueKey('purchase-paid-input'),
                            controller: paidCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: t(
                                'المدفوع نقداً (ج.م)',
                                'Paid Now EGP',
                              ),
                              prefixIcon: const Icon(Icons.payments_outlined),
                            ),
                            onSubmitted: (_) => promptCompletionActions(),
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t(
                                'فروق تقريب المورد',
                                'Supplier Rounding Variance',
                              ),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            Text(
                              '${(varianceMinor / 100).toStringAsFixed(2)} ج.م',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: varianceMinor == 0
                                    ? const Color(0xFF334155)
                                    : Colors.amber.shade900,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (editing && repo.owner && repo.counter)
                      TextButton.icon(
                        key: const ValueKey('purchase-screen-void'),
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                        onPressed: busy ? null : confirmVoid,
                        icon: const Icon(Icons.delete_forever_outlined),
                        label: Text(
                          t(
                            'إلغاء / حذف الفاتورة بالكامل',
                            'Cancel / delete whole invoice',
                          ),
                        ),
                      ),
                    if (widget.initialDraft != null && repo.owner)
                      TextButton.icon(
                        key: const ValueKey('purchase-screen-discard-draft'),
                        onPressed: busy ? null : confirmDiscardDraft,
                        icon: const Icon(Icons.delete_outline),
                        label: Text(t('حذف المسودة', 'Delete draft')),
                      ),
                    FilledButton.icon(
                      focusNode: completeBtnFocus,
                      onPressed: busy ? null : promptCompletionActions,
                      icon: const Icon(Icons.check_circle),
                      label: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 10,
                        ),
                        child: Text(
                          t(
                            'إنهاء الفاتورة (Enter)',
                            'Complete Invoice (Enter)',
                          ),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool> _confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(t('لا، رجوع', 'No, go back')),
            ),
            FilledButton(
              key: const ValueKey('purchase-confirm-yes'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> confirmVoid() async {
    final doc = widget.existingInvoice!;
    final ok = await _confirm(
      t('إلغاء الفاتورة بالكامل؟', 'Cancel the whole invoice?'),
      t(
        'هيتم إلغاء الفاتورة ${doc['reference'] ?? ''} بالكامل: كل كمياتها هتتشال من المخزن وقيمتها هتتشال من حساب المورد.\n'
            'ده مسموح بس لو مفيش حاجة اتباعت أو اترجعت منها ومفيش دفعات مسجلة عليها. متأكد؟',
        'All its stock and its amount on the supplier account will be reversed. Continue?',
      ),
      t('أيوه، الغي الفاتورة', 'Yes, cancel it'),
    );
    if (!ok || !mounted) return;
    setState(() {
      busy = true;
      errorMessage = null;
      successMessage = null;
    });
    try {
      await repo.voidPurchase(doc['id'] as String);
      if (!mounted) return;
      setState(
        () => successMessage = t(
          'اتلغت الفاتورة بالكامل، واتعكس المخزون وحساب المورد.',
          'Invoice cancelled; stock and supplier balance reversed.',
        ),
      );
      Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) setState(() => errorMessage = userErrorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> confirmDiscardDraft() async {
    final ok = await _confirm(
      t('حذف المسودة؟', 'Delete this draft?'),
      t(
        'المسودة هتتشال من القائمة. المخزون مش هيتأثر لأنها لسه ما اتستلمتش.',
        'The draft is removed. Stock is not affected.',
      ),
      t('أيوه، احذفها', 'Yes, delete it'),
    );
    if (!ok || !mounted) return;
    try {
      await repo.discardDraft(widget.initialDraft!);
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) setState(() => errorMessage = userErrorText(e));
    }
  }

  Widget _footerFigure(String label, int minor) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.bodySmall),
      Text(
        '${(minor / 100).toStringAsFixed(2)} ج.م',
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
    ],
  );

  Widget _headerCell(String label, double width) => SizedBox(
    width: width,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
      ),
    ),
  );

  Widget _buildLineRow(int rowIndex) {
    final l = lines[rowIndex];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          // 1. Item Name
          SizedBox(
            width: 220,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: TextField(
                key: ValueKey('purchase-item-$rowIndex'),
                controller: l.itemCtrl,
                focusNode: l.itemFocus,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: t('اسم الصنف أو الباركود', 'Item name / barcode'),
                  suffixIcon: l.product != null
                      ? const Icon(
                          Icons.check_circle,
                          color: Colors.green,
                          size: 16,
                        )
                      : null,
                ),
                onTap: () => setState(() => activeRowIndex = rowIndex),
                onChanged: (_) => setState(() {
                  activeRowIndex = rowIndex;
                  // A different item means a new line (and a new batch).
                  l.product = null;
                  l.batchId = null;
                }),
                onSubmitted: (_) => onCellSubmitted(rowIndex, 0),
              ),
            ),
          ),

          // Category selector (Regular / Special +2% / Other 0%)
          SizedBox(
            width: 140,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: DropdownButtonFormField<PurchaseItemCategory>(
                initialValue: l.category,
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(isDense: true),
                items: [
                  DropdownMenuItem(
                    value: PurchaseItemCategory.regular,
                    child: Text(
                      t('عادي (محلي)', 'Regular'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  DropdownMenuItem(
                    value: PurchaseItemCategory.special,
                    child: Text(
                      t('خاص (+2%)', 'Special +2%'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  DropdownMenuItem(
                    value: PurchaseItemCategory.other,
                    child: Text(
                      t('أخرى (0%)', 'Other 0%'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) {
                    setState(() => l.setCategory(val));
                  }
                },
              ),
            ),
          ),

          // 2. Quantity (Boxes)
          _numCell(l.boxesCtrl, l.boxesFocus, 85, rowIndex, 1),
          // 3. Parts / Sub-units (Strips)
          _numCell(l.partsCtrl, l.partsFocus, 85, rowIndex, 2),
          SizedBox(
            width: 70,
            child: Checkbox(
              key: ValueKey('purchase-taxable-$rowIndex'),
              value: l.taxable,
              onChanged: (v) => setState(() => l.setTaxable(v == true)),
            ),
          ),
          // 4. Tax %
          _numCell(l.taxCtrl, l.taxFocus, 85, rowIndex, 3),
          // 5. Base Discount %
          _numCell(
            l.discountCtrl,
            l.discountFocus,
            85,
            rowIndex,
            4,
            missing: l.discountMissing,
          ),
          // 6. Extra Discount %
          _numCell(l.extraDiscountCtrl, l.extraDiscountFocus, 85, rowIndex, 5),
          // 7. Expiry Date
          SizedBox(
            width: 120,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: TextField(
                key: ValueKey('purchase-expiry-$rowIndex'),
                controller: l.expiryCtrl,
                focusNode: l.expiryFocus,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'MM/YY',
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => onCellSubmitted(rowIndex, 6),
              ),
            ),
          ),
          // 8. Bonus Units
          _numCell(l.bonusCtrl, l.bonusFocus, 85, rowIndex, 7),

          // Public Price (MSRP)
          SizedBox(
            width: 95,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                l.boxPublicPriceEgp.toStringAsFixed(2),
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
          ),

          // Manual line net (matches the paper invoice exactly)
          SizedBox(
            width: 110,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: TextField(
                key: ValueKey('purchase-net-override-$rowIndex'),
                controller: l.netOverrideCtrl,
                focusNode: l.netOverrideFocus,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: (l.computedLineTotalMinor / 100).toStringAsFixed(2),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => onCellSubmitted(rowIndex, 8),
              ),
            ),
          ),

          // Line net
          SizedBox(
            width: 105,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                (l.expectedLineTotalMinor / 100).toStringAsFixed(2),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                  color: l.manualNetMinor != null
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
              ),
            ),
          ),

          // Net cost per box after bonus
          SizedBox(
            width: 115,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                l.netUnitCostAfterBonusEgp.toStringAsFixed(2),
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
          ),

          // Remove line button
          SizedBox(
            width: 40,
            child: IconButton(
              key: ValueKey('purchase-remove-row-$rowIndex'),
              tooltip: t('حذف الصنف ده من الفاتورة', 'Remove this item'),
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () => setState(() {
                final removed = lines.removeAt(rowIndex);
                removed.dispose();
                // The last row is cleared, never left with no row to type in.
                if (lines.isEmpty) lines.add(PurchaseInvoiceLineState());
                if (activeRowIndex >= lines.length) {
                  activeRowIndex = lines.length - 1;
                }
              }),
            ),
          ),
        ],
      ),
    );
  }

  Widget _numCell(
    TextEditingController ctrl,
    FocusNode focus,
    double width,
    int rowIndex,
    int colIndex, {
    bool missing = false,
  }) => SizedBox(
    width: width,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: TextField(
        key: ValueKey('purchase-cell-$rowIndex-$colIndex'),
        controller: ctrl,
        focusNode: focus,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: missing
            ? InputDecoration(
                isDense: true,
                hintText: t('مطلوب', 'Required'),
                filled: true,
                fillColor: Theme.of(context).colorScheme.errorContainer,
              )
            : const InputDecoration(isDense: true),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => onCellSubmitted(rowIndex, colIndex),
      ),
    ),
  );
}
