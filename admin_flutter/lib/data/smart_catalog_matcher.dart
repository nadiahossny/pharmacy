import 'dart:math';
import '../services/smart_invoice_parser.dart';
import 'purchase_math.dart';
import 'catalog_search.dart';
import 'ledger.dart';

enum SmartRowStatus {
  /// Green: High-confidence match to an existing product with clean fields.
  matched,

  /// Amber: Ambiguous catalog candidates, concentration check, or low OCR confidence.
  needsReview,

  /// Blue: Not found in catalog — pharmacist can toggle auto-create on commit.
  newItem,
}

class CatalogMatchCandidate {
  final Product product;
  final double score;
  final bool exactCodeMatch;
  final bool concentrationMismatch;

  const CatalogMatchCandidate({
    required this.product,
    required this.score,
    this.exactCodeMatch = false,
    this.concentrationMismatch = false,
  });
}

/// Mutable verification state for one extracted invoice/nawakes row in the UI.
class SmartReviewRow {
  final int index;
  final ExtractedInvoiceRow source;

  Product? matchedProduct;
  List<CatalogMatchCandidate> candidates;
  SmartRowStatus initialStatus;

  double quantity;
  int bonus;
  double? publicPrice;
  double? discountPct;
  double? netUnitCost;

  /// Extra (company / tier) discount, applied after [discountPct]:
  /// public × (1 − base%) × (1 − extra%) × (1 + tax%).
  double extraDiscountPct = 0;

  /// Tax on this line; 0 = exempt.
  double taxPct = 0;
  String batchNumber;
  String expiry; // MM/YYYY
  String preferredVendor;

  bool autoCreateNewProduct;
  bool updateCatalogPrice;
  bool? _manualUpdateCatalogPrice;
  bool confirmed;

  SmartReviewRow({
    required this.index,
    required this.source,
    required this.matchedProduct,
    required this.candidates,
    required this.initialStatus,
    required this.quantity,
    required this.bonus,
    required this.publicPrice,
    required this.discountPct,
    required this.netUnitCost,
    required this.batchNumber,
    required this.expiry,
    required this.preferredVendor,
    this.autoCreateNewProduct = false,
    bool? updateCatalogPrice,
    this.confirmed = false,
  }) : updateCatalogPrice = updateCatalogPrice ?? false,
       _manualUpdateCatalogPrice = updateCatalogPrice {
    _syncDerivedPricing();
    _syncDefaultPriceToggle();
  }

  void _syncDerivedPricing() {
    if (netUnitCost == null && publicPrice != null && publicPrice! > 0) {
      final disc = (discountPct ?? 0.0).clamp(0.0, 100.0);
      netUnitCost = double.parse(
        (publicPrice! * (1.0 - disc / 100.0)).toStringAsFixed(2),
      );
    } else if (discountPct == null &&
        publicPrice != null &&
        publicPrice! > 0 &&
        netUnitCost != null &&
        netUnitCost! <= publicPrice!) {
      discountPct = double.parse(
        ((1.0 - netUnitCost! / publicPrice!) * 100.0).toStringAsFixed(2),
      );
    } else if (publicPrice == null && matchedProduct != null) {
      final catPrice = catalogPublicPrice;
      if (catPrice != null && catPrice > 0) {
        publicPrice = catPrice;
        if (netUnitCost == null) {
          final disc = (discountPct ?? matchedProduct!.discountPct.toDouble())
              .clamp(0.0, 100.0);
          discountPct ??= disc;
          netUnitCost = double.parse(
            (catPrice * (1.0 - disc / 100.0)).toStringAsFixed(2),
          );
        }
      }
    }
  }

  void _syncDefaultPriceToggle() {
    if (_manualUpdateCatalogPrice != null) return;
    final cat = catalogPublicPrice;
    final inv = publicPrice;
    if (cat != null && inv != null && (inv - cat).abs() >= 0.01) {
      // User preference: default ON when invoice public price is higher, OFF when lower
      updateCatalogPrice = inv > cat;
    } else {
      updateCatalogPrice = false;
    }
  }

  void setManualPriceUpdateToggle(bool value) {
    _manualUpdateCatalogPrice = value;
    updateCatalogPrice = value;
  }

  void selectProduct(Product? product) {
    matchedProduct = product;
    if (product != null) {
      autoCreateNewProduct = false;
      if (publicPrice == null) {
        final cp = catalogPublicPrice;
        if (cp != null && cp > 0) publicPrice = cp;
      }
      if (discountPct == null && product.discountPct > 0) {
        discountPct = product.discountPct.toDouble();
      }
      if (extraDiscountPct == 0 && product.extraDiscount > 0) {
        extraDiscountPct = product.extraDiscount.toDouble();
      }
      if (taxPct == 0 && product.taxPct > 0) {
        taxPct = product.taxPct.toDouble();
      }
      _syncDerivedPricing();
    }
    _manualUpdateCatalogPrice = null;
    _syncDefaultPriceToggle();
  }

  void _recomputeNet() {
    if (publicPrice != null && publicPrice! > 0 && discountPct != null) {
      netUnitCost = double.parse(
        PurchaseMath.unitNet(
          publicPrice: publicPrice!,
          baseDiscountPct: discountPct!,
          extraDiscountPct: extraDiscountPct,
          taxPct: taxPct,
        ).toStringAsFixed(2),
      );
    }
  }

  void updatePublicPrice(double? nextPrice) {
    publicPrice = nextPrice;
    _recomputeNet();
    _syncDefaultPriceToggle();
  }

  void updateDiscountPct(double? nextDisc) {
    discountPct = nextDisc;
    _recomputeNet();
  }

  void updateExtraDiscountPct(double? next) {
    extraDiscountPct = (next ?? 0).clamp(0.0, 100.0);
    discountPct ??= 0;
    _recomputeNet();
  }

  void updateTaxPct(double? next) {
    taxPct = (next ?? 0).clamp(0.0, 100.0);
    discountPct ??= 0;
    _recomputeNet();
  }

  void updateNetUnitCost(double? nextCost) {
    netUnitCost = nextCost;
    // A typed net is a manual override; only derive the base discount back
    // when no extra discount / tax is involved (it would be ambiguous).
    if (extraDiscountPct == 0 &&
        taxPct == 0 &&
        publicPrice != null &&
        publicPrice! > 0 &&
        netUnitCost != null &&
        netUnitCost! <= publicPrice!) {
      discountPct = double.parse(
        ((1.0 - netUnitCost! / publicPrice!) * 100.0).toStringAsFixed(2),
      );
    }
  }

  /// Current catalog pack public price in EGP (if matched).
  double? get catalogPublicPrice {
    final p = matchedProduct;
    if (p == null) return null;
    return p.priceFor(p.pack) / 100.0;
  }

  /// Flags `سعر الجمهور اتغير` when invoice Public Price differs from DB catalog price.
  bool get hasPriceChange {
    final cat = catalogPublicPrice;
    final inv = publicPrice;
    if (cat == null || inv == null || inv <= 0) return false;
    return (inv - cat).abs() >= 0.01;
  }

  /// Effective Unit Cost diluted by Bonus:
  /// `Effective Cost = (Qty * Net Unit Price) / (Qty + Bonus)`
  double get effectiveUnitCost {
    final net = netUnitCost ?? publicPrice ?? 0.0;
    final totalUnits = quantity + bonus;
    if (totalUnits <= 0 || quantity <= 0) return 0.0;
    return (quantity * net) / totalUnits;
  }

  /// Line net invoice value in EGP (`Qty * Net Unit Cost`, bonus is free).
  double get lineNetTotalEgp {
    final net = netUnitCost ?? publicPrice ?? 0.0;
    if (quantity <= 0 || net <= 0) return 0.0;
    return quantity * net;
  }

  String? get normalizedIsoExpiry => SmartInvoiceParser.expiryToIsoDate(expiry);

  bool isExpiredAt(DateTime now) {
    final iso = normalizedIsoExpiry;
    if (iso == null) return false;
    final exp = DateTime.tryParse(iso);
    if (exp == null) return false;
    final today = DateTime(now.year, now.month, now.day);
    return exp.isBefore(today);
  }

  /// Flags Short-Dated Expiry when expiry is within 6 months (183 days) of [now].
  bool isShortDatedAt(DateTime now) {
    final iso = normalizedIsoExpiry;
    if (iso == null) return false;
    final exp = DateTime.tryParse(iso);
    if (exp == null) return false;
    final today = DateTime(now.year, now.month, now.day);
    if (exp.isBefore(today)) return false;
    final sixMonthsOut = DateTime(now.year, now.month + 6, now.day);
    return !exp.isAfter(sixMonthsOut);
  }

  SmartRowStatus currentStatus(SmartImportMode mode, DateTime now) {
    if (matchedProduct == null) {
      if (autoCreateNewProduct) return SmartRowStatus.newItem;
      return candidates.isNotEmpty
          ? SmartRowStatus.needsReview
          : SmartRowStatus.newItem;
    }
    if (confirmed) return SmartRowStatus.matched;
    if (initialStatus == SmartRowStatus.needsReview) {
      return SmartRowStatus.needsReview;
    }
    if (mode == SmartImportMode.vendorInvoice) {
      if (normalizedIsoExpiry == null || isExpiredAt(now)) {
        return SmartRowStatus.needsReview;
      }
      if ((netUnitCost ?? 0) <= 0 && (publicPrice ?? 0) <= 0) {
        return SmartRowStatus.needsReview;
      }
    }
    return SmartRowStatus.matched;
  }

  /// Why this line is "يحتاج مراجعة", in plain Egyptian Arabic, each with
  /// what to do. Empty when the line needs nothing.
  List<String> reviewReasons(SmartImportMode mode, DateTime now) {
    if (currentStatus(mode, now) != SmartRowStatus.needsReview) return const [];
    final reasons = <String>[];
    final product = matchedProduct;
    if (product == null) {
      reasons.add(
        'مش لاقيين صنف مطابق بالظبط في الكتالوج. اختاري من الاقتراحات أو دوسي «بحث بالكتالوج»، أو سجّليه صنف جديد.',
      );
      return reasons;
    }
    if (!confirmed && initialStatus == SmartRowStatus.needsReview) {
      final candidate = candidates
          .where((c) => c.product.id == product.id)
          .firstOrNull;
      final c = source.confidence;
      if (candidate?.concentrationMismatch ?? false) {
        reasons.add(
          'التركيز المكتوب في الفاتورة مختلف عن «${product.name}». اتأكدي إنه نفس الصنف.',
        );
      } else if (candidate == null || !candidate.exactCodeMatch) {
        reasons.add(
          'الاسم في الفاتورة مش مطابق بالظبط للكتالوج، واخترنا أقرب صنف «${product.name}». اتأكدي إنه نفس الصنف.',
        );
      }
      if (c.itemName < 0.78) {
        reasons.add('اسم الصنف مش واضح في صورة الفاتورة.');
      }
      if (c.quantity < 0.80) {
        reasons.add('الكمية مش واضحة في الفاتورة، راجعيها.');
      }
      if (c.publicPrice < 0.78 || c.netUnitCost < 0.78) {
        reasons.add('السعر مش واضح في الفاتورة، راجعي سعر الجمهور والصيدلي.');
      }
      if (c.expiry < 0.75) {
        reasons.add('تاريخ الصلاحية مش واضح في الفاتورة، راجعيه.');
      }
    }
    if (mode == SmartImportMode.vendorInvoice) {
      if (normalizedIsoExpiry == null) {
        reasons.add('مفيش تاريخ صلاحية. اكتبيه (شهر/سنة).');
      } else if (isExpiredAt(now)) {
        reasons.add('تاريخ الصلاحية منتهي. راجعيه أو ارفضي الصنف.');
      }
      if ((netUnitCost ?? 0) <= 0 && (publicPrice ?? 0) <= 0) {
        reasons.add('مفيش سعر. اكتبي سعر الجمهور أو سعر الصيدلي.');
      }
    }
    if (reasons.isEmpty) {
      reasons.add('راجعي بيانات السطر ده.');
    }
    return reasons;
  }

  bool isReadyToCommit(SmartImportMode mode, DateTime now) {
    if (quantity <= 0 && bonus <= 0) return false;
    if (matchedProduct == null && !autoCreateNewProduct) return false;
    if (mode == SmartImportMode.vendorInvoice) {
      if (quantity.round() <= 0) return false;
      if (normalizedIsoExpiry == null || isExpiredAt(now)) return false;
      if (autoCreateNewProduct && (publicPrice ?? 0) <= 0) return false;
    }
    return true;
  }
}

class SmartCatalogMatcher {
  static const Set<String> _dosageFormNoise = {
    // English dosage & packaging noise
    'tab',
    'tabs',
    'tablet',
    'tablets',
    'cap',
    'caps',
    'capsule',
    'capsules',
    'amp',
    'amps',
    'ampoule',
    'ampoules',
    'ampule',
    'vial',
    'vials',
    'syr',
    'syrup',
    'susp',
    'suspension',
    'sach',
    'sachet',
    'sachets',
    'sh',
    'cream',
    'cr',
    'oint',
    'ointment',
    'gel',
    'spray',
    'spry',
    'drop',
    'drops',
    'lotion',
    'supp',
    'suppository',
    'suppositories',
    'film',
    'films',
    'fct',
    'strip',
    'strips',
    'pack',
    'box',
    'pcs',
    // Arabic dosage & packaging noise (normalized)
    'قرص',
    'اقراص',
    'كبسول',
    'كبسوله',
    'كبسولات',
    'امبول',
    'امبوله',
    'امبولات',
    'فيال',
    'شراب',
    'معلق',
    'دواء',
    'كريم',
    'مرهم',
    'جل',
    'بخاخ',
    'سبراي',
    'نقط',
    'قطره',
    'لبوس',
    'اقماع',
    'لبوسه',
    'اكياس',
    'كيس',
    'شريط',
    'علبه',
    'عبوه',
  };

  final List<_IndexedCatalogProduct> _indexed;
  final Map<String, List<Product>> _byCode;

  SmartCatalogMatcher(Iterable<Product> catalog)
    : _indexed = catalog.map(_IndexedCatalogProduct.fromProduct).toList(),
      _byCode = _buildCodeIndex(catalog);

  /// Digit-only barcodes match with or without leading zeros (UPC / EAN).
  static String? _zeroKey(String k) {
    if (!RegExp(r'^\d+$').hasMatch(k)) return null;
    final z = k.replaceFirst(RegExp(r'^0+'), '');
    return z.length >= 6 ? '0:$z' : null;
  }

  static Map<String, List<Product>> _buildCodeIndex(Iterable<Product> catalog) {
    final map = <String, List<Product>>{};
    void addKey(String raw, Product p) {
      final k = SmartInvoiceParser.normalizeDigits(raw).toLowerCase().trim();
      if (k.isEmpty) return;
      (map[k] ??= <Product>[]).add(p);
      final z = _zeroKey(k);
      if (z != null && z != k) (map[z] ??= <Product>[]).add(p);
    }

    for (final p in catalog) {
      addKey(p.barcode, p);
      addKey(p.sourceCode, p);
      addKey(p.id, p);
    }
    return map;
  }

  List<SmartReviewRow> matchExtractedRows(
    List<ExtractedInvoiceRow> extracted, {
    required SmartImportMode mode,
    String defaultVendor = '',
  }) {
    final out = <SmartReviewRow>[];
    for (var i = 0; i < extracted.length; i++) {
      out.add(
        matchSingleRow(
          index: i,
          row: extracted[i],
          mode: mode,
          defaultVendor: defaultVendor,
        ),
      );
    }
    return out;
  }

  SmartReviewRow matchSingleRow({
    required int index,
    required ExtractedInvoiceRow row,
    required SmartImportMode mode,
    String defaultVendor = '',
  }) {
    final vendor = row.vendor.isNotEmpty ? row.vendor : defaultVendor;
    final extractedProfile = _NameProfile.parse(row.itemName);

    // 1. Exact Barcode or SKU match
    final codeKey = SmartInvoiceParser.normalizeDigits(
      row.code,
    ).toLowerCase().trim();
    if (codeKey.isNotEmpty) {
      final zero = _zeroKey(codeKey);
      final exactHits = {
        for (final p in [
          ...?_byCode[codeKey],
          if (zero != null) ...?_byCode[zero],
        ])
          if (p.data['is_active'] != false) p.id: p,
      }.values.toList();
      if (exactHits.length > 1) {
        // Several active items share this barcode: never guess. List them all
        // on top and let the pharmacist choose.
        return SmartReviewRow(
          index: index,
          source: row,
          matchedProduct: null,
          candidates: [
            for (final p in exactHits)
              CatalogMatchCandidate(
                product: p,
                score: 1.0,
                exactCodeMatch: true,
              ),
          ],
          initialStatus: SmartRowStatus.needsReview,
          quantity: row.quantity,
          bonus: row.bonus,
          publicPrice: row.publicPrice,
          discountPct: row.discountPct,
          netUnitCost: row.netUnitCost,
          batchNumber: row.batchNumber,
          expiry: row.expiry,
          preferredVendor: vendor,
          confirmed: false,
        );
      }
      if (exactHits.length == 1) {
        final hit = exactHits.single;
        final hitProfile = _NameProfile.parse(
          '${hit.name} ${hit.data['name_ar'] ?? ''} ${hit.data['strength'] ?? ''}',
        );
        final concConflict = _hasConcentrationConflict(
          extractedProfile.concentrations,
          hitProfile.concentrations,
        );
        final candidate = CatalogMatchCandidate(
          product: hit,
          score: concConflict ? 0.72 : 1.0,
          exactCodeMatch: true,
          concentrationMismatch: concConflict,
        );
        final needsReview =
            concConflict || row.confidence.hasLowCriticalConfidence;
        return SmartReviewRow(
          index: index,
          source: row,
          matchedProduct: hit,
          candidates: [candidate],
          initialStatus: needsReview
              ? SmartRowStatus.needsReview
              : SmartRowStatus.matched,
          quantity: row.quantity,
          bonus: row.bonus,
          publicPrice: row.publicPrice,
          discountPct: row.discountPct,
          netUnitCost: row.netUnitCost,
          batchNumber: row.batchNumber,
          expiry: row.expiry,
          preferredVendor: vendor,
          confirmed: !needsReview,
        );
      }
    }

    // 2. Normalized bilingual name + exact concentration matching
    final scored = <CatalogMatchCandidate>[];
    for (final entry in _indexed) {
      final (score, concConflict) = _scoreAgainstProduct(
        extractedProfile,
        entry,
      );
      if (score >= 0.36) {
        scored.add(
          CatalogMatchCandidate(
            product: entry.product,
            score: score,
            concentrationMismatch: concConflict,
          ),
        );
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    final topCandidates = scored.take(5).toList();

    if (topCandidates.isEmpty || topCandidates.first.score < 0.52) {
      return SmartReviewRow(
        index: index,
        source: row,
        matchedProduct: null,
        candidates: topCandidates,
        initialStatus: SmartRowStatus.newItem,
        quantity: row.quantity,
        bonus: row.bonus,
        publicPrice: row.publicPrice,
        discountPct: row.discountPct,
        netUnitCost: row.netUnitCost,
        batchNumber: row.batchNumber,
        expiry: row.expiry,
        preferredVendor: vendor,
        autoCreateNewProduct: false,
        confirmed: false,
      );
    }

    final best = topCandidates.first;
    final runnerUpGap = topCandidates.length > 1
        ? best.score - topCandidates[1].score
        : 1.0;

    final highConfidenceMatch =
        best.score >= 0.86 &&
        !best.concentrationMismatch &&
        runnerUpGap >= 0.07 &&
        !row.confidence.hasLowCriticalConfidence;

    return SmartReviewRow(
      index: index,
      source: row,
      matchedProduct: highConfidenceMatch
          ? best.product
          : (best.score >= 0.68 && !best.concentrationMismatch
                ? best.product
                : null),
      candidates: topCandidates,
      initialStatus: highConfidenceMatch
          ? SmartRowStatus.matched
          : SmartRowStatus.needsReview,
      quantity: row.quantity,
      bonus: row.bonus,
      publicPrice: row.publicPrice,
      discountPct: row.discountPct,
      netUnitCost: row.netUnitCost,
      batchNumber: row.batchNumber,
      expiry: row.expiry,
      preferredVendor: vendor,
      confirmed: highConfidenceMatch,
    );
  }

  /// Extracts suggested `pack_units` from drug name like `HIBIOTIC 1000MG 16TAB` -> `16`,
  /// defaulting to `1` if unspecified (e.g. creams, syrups, sprays).
  static int inferPackUnitsFromName(String rawName) {
    final norm = SmartInvoiceParser.normalizeDigits(rawName).toLowerCase();
    final m = RegExp(
      r'\b(\d{1,3})\s*(?:tab|tabs|tablet|tablets|cap|caps|capsule|capsules|amp|amps|sachet|sachets|sach|sh|supp|film|films|قرص|اقراص|أقراص|كبسول|كبسولة|امبول|أمبول|كيس|اكياس|أكياس)\b',
    ).firstMatch(norm);
    if (m != null) {
      final n = int.tryParse(m.group(1)!) ?? 1;
      if (n >= 1 && n <= 200) return n;
    }
    return 1;
  }

  /// Extracts canonical concentration strings (e.g. `500mg`, `1000mg` from `1g`, `0.05%`, `160/12.5`).
  static Set<String> extractConcentrations(String raw) =>
      _NameProfile.parse(raw).concentrations;

  /// Strips dosage/pack noise while preserving core drug name tokens.
  static String extractCoreDrugName(String raw) =>
      _NameProfile.parse(raw).coreText;

  static (double score, bool concentrationConflict) _scoreAgainstProduct(
    _NameProfile query,
    _IndexedCatalogProduct target,
  ) {
    var bestNameScore = 0.0;
    for (final variant in target.nameVariants) {
      if (variant.coreText.isEmpty || query.coreText.isEmpty) continue;
      if (variant.coreText == query.coreText) {
        bestNameScore = 1.0;
        break;
      }
      final tokenSim = _tokenSimilarity(query.coreTokens, variant.coreTokens);
      final editSim = _diceBigramSimilarity(query.coreText, variant.coreText);
      final combined = 0.65 * tokenSim + 0.35 * editSim;
      if (combined > bestNameScore) bestNameScore = combined;
    }

    if (bestNameScore < 0.35) return (0.0, false);

    final concConflict = _hasConcentrationConflict(
      query.concentrations,
      target.concentrations,
    );
    if (concConflict) {
      // Dangerous mix-up guard (e.g. 500mg vs 1g): cap score so it is NEVER Green Matched,
      // but surface in Amber candidate dropdown if core drug name matches!
      return ((bestNameScore * 0.68).clamp(0.0, 0.74), true);
    }

    var finalScore = bestNameScore;
    if (query.concentrations.isNotEmpty && target.concentrations.isNotEmpty) {
      if (query.concentrations.containsAll(target.concentrations) &&
          target.concentrations.containsAll(query.concentrations)) {
        finalScore = min(1.0, finalScore + 0.08);
      }
    } else if (query.concentrations.isNotEmpty !=
        target.concentrations.isNotEmpty) {
      // One side specifies concentration and the other doesn't -> slight caution penalty
      finalScore *= 0.90;
    }

    return (finalScore.clamp(0.0, 1.0), false);
  }

  static bool _hasConcentrationConflict(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return false;
    return !a.containsAll(b) || !b.containsAll(a);
  }

  static double _tokenSimilarity(List<String> a, List<String> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    var matched = 0.0;
    for (final ta in a) {
      var bestTok = 0.0;
      for (final tb in b) {
        if (ta == tb) {
          bestTok = 1.0;
          break;
        }
        if (ta.length >= 4 && tb.length >= 4) {
          if (ta.startsWith(tb) || tb.startsWith(ta)) {
            bestTok = max(
              bestTok,
              min(ta.length, tb.length) / max(ta.length, tb.length),
            );
          } else {
            bestTok = max(bestTok, _diceBigramSimilarity(ta, tb) * 0.9);
          }
        }
      }
      matched += bestTok;
    }
    return (2.0 * matched) / (a.length + b.length);
  }

  static double _diceBigramSimilarity(String a, String b) {
    if (a == b) return 1.0;
    if (a.length < 2 || b.length < 2) return 0.0;
    final bgA = <String, int>{};
    for (var i = 0; i < a.length - 1; i++) {
      final sub = a.substring(i, i + 2);
      bgA[sub] = (bgA[sub] ?? 0) + 1;
    }
    var intersection = 0;
    for (var i = 0; i < b.length - 1; i++) {
      final sub = b.substring(i, i + 2);
      final count = bgA[sub] ?? 0;
      if (count > 0) {
        intersection++;
        bgA[sub] = count - 1;
      }
    }
    return (2.0 * intersection) / ((a.length - 1) + (b.length - 1));
  }
}

class _IndexedCatalogProduct {
  final Product product;
  final List<_NameProfile> nameVariants;
  final Set<String> concentrations;

  _IndexedCatalogProduct({
    required this.product,
    required this.nameVariants,
    required this.concentrations,
  });

  factory _IndexedCatalogProduct.fromProduct(Product p) {
    final rawNames = <String>[
      p.name,
      if ((p.data['name_ar'] as String? ?? '').trim().isNotEmpty)
        '${p.data['name_ar']}',
      if ((p.data['detail_name'] as String? ?? '').trim().isNotEmpty)
        '${p.data['detail_name']}',
      ...(p.data['aliases'] as List? ?? const []).map((e) => '$e'),
    ];
    final strengthHint = '${p.data['strength'] ?? ''}'.trim();
    final variants = rawNames
        .map(
          (n) =>
              _NameProfile.parse(strengthHint.isEmpty ? n : '$n $strengthHint'),
        )
        .where((v) => v.coreText.isNotEmpty)
        .toList();
    final allConcs = <String>{
      for (final v in variants) ...v.concentrations,
      ..._NameProfile.parse(strengthHint).concentrations,
    };
    return _IndexedCatalogProduct(
      product: p,
      nameVariants: variants,
      concentrations: allConcs,
    );
  }
}

class _NameProfile {
  final List<String> coreTokens;
  final String coreText;
  final Set<String> concentrations;

  const _NameProfile({
    required this.coreTokens,
    required this.coreText,
    required this.concentrations,
  });

  static _NameProfile parse(String raw) {
    var norm = searchText(
      raw,
    ).replaceAll('ة', 'ه').replaceAll(RegExp(r'[,،()\[\]]'), ' ');

    final concentrations = <String>{};

    // 1. Extract slash ratio concentrations e.g. "642.9mg/5ml", "160/12.5", "5/160/12.5"
    norm = norm.replaceAllMapped(
      RegExp(
        r'\b(\d+(?:\.\d+)?)\s*(mg|mcg|gm|g|iu|مجم|جم)?\s*/\s*(\d+(?:\.\d+)?(?:\s*/\s*\d+(?:\.\d+)?)?)\s*(ml|mg|مل)?\b',
      ),
      (m) {
        final left = _canonicalUnit(m.group(1)!, m.group(2) ?? '');
        final rightNum = m.group(3)!.replaceAll(' ', '');
        final rightUnit = _normUnitLabel(m.group(4) ?? '');
        concentrations.add('$left/$rightNum$rightUnit');
        return ' ';
      },
    );

    // 2. Extract explicit strength tokens e.g. 500mg, 1g, 1gm, 0.025%, 100iu, 120ml/120cc
    norm = norm.replaceAllMapped(
      RegExp(
        r'(\d+(?:\.\d+)?)\s*(mg|mcg|ug|gm|g|kg|iu|ml|cc|%|مجم|ملجم|جم|جرام|مل|وحدة|وحده)\b',
      ),
      (m) {
        final numStr = m.group(1)!;
        final unitRaw = m.group(2)!;
        // Treat pure volume >= 30ml/cc on syrups/sprays/creams gently or canonicalize
        final canon = _canonicalUnit(numStr, unitRaw);
        concentrations.add(canon);
        return ' ';
      },
    );

    // 3. Strip pack-count + dosage form combinations like "20tab", "30 قرص", "14 tab.", "6amp"
    norm = norm.replaceAll(
      RegExp(
        r'\b\d{1,3}\s*(?:tab|tabs|tablet|tablets|cap|caps|capsule|capsules|amp|amps|ampoule|vial|vials|sachet|sachets|sach|sh|supp|film|films|fct|قرص|اقراص|كبسول|كبسوله|كبسولات|امبول|امبوله|كيس|اكياس|شريط|لبوس)\b',
      ),
      ' ',
    );

    // 4. Tokenize remaining text & strip standalone dosage form noise
    final rawTokens = norm
        .replaceAll(RegExp(r'[.\-_/+]+'), ' ')
        .split(RegExp(r'\s+'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();

    final coreTokens = <String>[];
    for (final tok in rawTokens) {
      if (SmartCatalogMatcher._dosageFormNoise.contains(tok)) continue;
      // Standalone bare numbers after unit extraction (e.g. trailing pack count "20" or "5" mg without unit):
      // If it looks like a bare strength on products like "NEBILET 5" vs "NEBILET 10", keep <= 1000 only if no unit concentration was found!
      if (RegExp(r'^\d+(?:\.\d+)?$').hasMatch(tok)) {
        if (concentrations.isEmpty) {
          concentrations.add('${_cleanNum(tok)}u');
        }
        continue;
      }
      coreTokens.add(tok);
    }

    return _NameProfile(
      coreTokens: coreTokens,
      coreText: coreTokens.join(' '),
      concentrations: concentrations,
    );
  }

  static String _cleanNum(String s) {
    final d = double.tryParse(s);
    if (d == null) return s;
    if ((d - d.roundToDouble()).abs() < 1e-9) return d.round().toString();
    return d
        .toStringAsFixed(4)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  static String _normUnitLabel(String u) {
    switch (u) {
      case 'مجم':
      case 'ملجم':
      case 'mg':
        return 'mg';
      case 'جم':
      case 'جرام':
      case 'gm':
      case 'g':
        return 'g';
      case 'مل':
      case 'cc':
      case 'ml':
        return 'ml';
      case 'ug':
      case 'mcg':
        return 'mcg';
      case 'وحدة':
      case 'وحده':
      case 'iu':
        return 'iu';
      default:
        return u;
    }
  }

  /// Canonicalizes equivalent metric weights (`1g` / `1gm` -> `1000mg`, `0.5g` -> `500mg`)
  /// while keeping `500mg` distinct from `1000mg` (`1g`).
  static String _canonicalUnit(String numStr, String unitRaw) {
    final val = double.tryParse(numStr) ?? 0.0;
    final unit = _normUnitLabel(unitRaw);
    if (unit == 'g' && val > 0 && val <= 5) {
      // Convert grams <= 5g (like 0.5g, 1g, 2g antibiotics) to mg so 1g == 1000mg,
      // while topical 15gm / 30gm cream tubes stay as 15g / 30g!
      return '${_cleanNum('${val * 1000}')}mg';
    }
    return '${_cleanNum(numStr)}$unit';
  }
}
