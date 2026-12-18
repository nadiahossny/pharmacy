import 'ledger.dart';
import 'pharmacy_repository.dart';

/// وضع التجربة / بيانات اختبار شاملة.
/// Realistic Egyptian pharmacy test cases covering every edge case. Only ever
/// written into the local sandbox database (pharmacy id "demo"), which never
/// syncs to Supabase.
class SandboxSeed {
  static const supplierId = 'sandbox-supplier-pharmaoverseas';

  /// Barcode used by the "scan simulation" test case.
  static const scanBarcode = '6221025000017';

  static String _d(DateTime d) => d.toIso8601String().substring(0, 10);

  static Json _product({
    required String id,
    required String name,
    required String generic,
    required int pack,
    int? strip,
    required int packPrice, // EGP
    num? packCost, // EGP, null = unknown
    num? discountPct,
    int min = 5,
    String barcode = '',
    String category = 'أدوية',
    String vendor = 'فارما أوفرسيز',
    List<Json> batches = const [],
  }) {
    final unitMinor = (packPrice * 100 / pack).round();
    return {
      'id': id,
      'source_id': id.replaceFirst('sbx-', ''),
      'name': name,
      'generic_name': generic,
      'barcode': barcode,
      'pack_units': pack,
      'strip_units': ?strip,
      'price_minor': unitMinor,
      'pack_price_minor': packPrice * 100,
      if (strip != null) 'strip_price_minor': (packPrice * 100 * strip / pack).round(),
      'min_stock_alert': min,
      'category': category,
      'primary_vendor': vendor,
      if (packCost != null) 'cost_minor': packCost * 100 / pack,
      if (packCost != null) 'cost_source': 'actual',
      'discount_pct': ?discountPct,
      'is_active': true,
      'version': 1,
      'batches': batches,
      'sandbox': true,
    };
  }

  static Json _batch(String id, int qty, String? expiry, {num? unitCost}) => {
    'id': id,
    'batch_number': id.toUpperCase(),
    'quantity': qty,
    'expiry_date': expiry,
    'actual_expiry': expiry == null ? '' : expiry.substring(0, 7).replaceAll('-', '/'),
    'cost_minor': unitCost,
  };

  /// The test catalog. Exposed so tests can check every scenario exists.
  static List<Json> products(DateTime now) {
    final far = _d(now.add(const Duration(days: 420)));
    final soon = _d(now.add(const Duration(days: 45)));
    final past = _d(now.subtract(const Duration(days: 20)));
    return [
      // 1. Normal in-stock item: 10 boxes (3 strips × 10 tablets each).
      _product(
        id: 'sbx-panadol-extra',
        name: 'بنادول اكسترا 30 قرص',
        generic: 'باراسيتامول',
        pack: 30,
        strip: 10,
        packPrice: 66,
        packCost: 50.16,
        barcode: scanBarcode,
        batches: [_batch('sbx-b-panadol', 300, far, unitCost: 167.2)],
      ),
      // 2. Partial box: sell 1 strip out of 3.
      _product(
        id: 'sbx-concor',
        name: 'كونكور 5 مجم 30 قرص',
        generic: 'بيسوبرولول',
        pack: 30,
        strip: 10,
        packPrice: 99,
        packCost: 79.2,
        barcode: '6221025000024',
        batches: [_batch('sbx-b-concor', 90, far, unitCost: 264)],
      ),
      // 3. Zero stock (shortages report + POS "sell anyway").
      _product(
        id: 'sbx-voltaren',
        name: 'فولتارين 50 مجم 20 قرص',
        generic: 'ديكلوفيناك',
        pack: 20,
        strip: 10,
        packPrice: 54,
        packCost: 43.2,
        min: 20,
        barcode: '6221025000031',
      ),
      // 4. Low stock: 1 strip left, reorder level is 1 box.
      _product(
        id: 'sbx-nexium',
        name: 'نيكسيوم 40 مجم 14 قرص',
        generic: 'إيزوميبرازول',
        pack: 14,
        strip: 7,
        packPrice: 168,
        packCost: 134.4,
        min: 14,
        barcode: '6221025000048',
        batches: [_batch('sbx-b-nexium', 7, far, unitCost: 960)],
      ),
      // 5. Expired only (hard block; alternatives must still show).
      _product(
        id: 'sbx-cetal-syrup',
        name: 'سيتال شراب 100 مل',
        generic: 'باراسيتامول',
        pack: 1,
        packPrice: 23,
        packCost: 18.4,
        barcode: '6221025000055',
        batches: [_batch('sbx-b-cetal', 6, past, unitCost: 1840)],
      ),
      // 6. Near expiry (within 60 days).
      _product(
        id: 'sbx-brufen',
        name: 'بروفين 400 مجم 30 قرص',
        generic: 'إيبوبروفين',
        pack: 30,
        strip: 10,
        packPrice: 45,
        packCost: 36,
        barcode: '6221025000062',
        batches: [_batch('sbx-b-brufen', 60, soon, unitCost: 120)],
      ),
      // 7. Missing expiry date: sellable, flagged "needs review".
      _product(
        id: 'sbx-rivo',
        name: 'ريفو 320 مجم 20 قرص',
        generic: 'أسبرين',
        pack: 20,
        strip: 10,
        packPrice: 12,
        packCost: 9.6,
        barcode: '6221025000079',
        batches: [_batch('sbx-b-rivo', 100, null, unitCost: 48)],
      ),
      // 8a. Imported without cost or discount -> default-margin estimate.
      _product(
        id: 'sbx-vitc',
        name: 'فيتامين سي 1000 فوار 20 قرص',
        generic: 'فيتامين سي',
        pack: 20,
        packPrice: 95,
        category: 'مكملات مستورد',
        barcode: '6221025000086',
        batches: [_batch('sbx-b-vitc', 60, far)],
      ),
      // 8b. Imported with discount % only -> cost from discount.
      _product(
        id: 'sbx-antinal',
        name: 'أنتينال 200 مجم 24 كبسولة',
        generic: 'نيفوروكسازيد',
        pack: 24,
        strip: 12,
        packPrice: 36,
        discountPct: 25,
        barcode: '6221025000093',
        batches: [_batch('sbx-b-antinal', 48, far)],
      ),
      // 9. Same active ingredient group (paracetamol alternatives).
      _product(
        id: 'sbx-abimol',
        name: 'أبيمول 500 مجم 20 قرص',
        generic: 'باراسيتامول',
        pack: 20,
        strip: 10,
        packPrice: 18,
        packCost: 14.4,
        barcode: '6221025000109',
        batches: [_batch('sbx-b-abimol', 200, far, unitCost: 72)],
      ),
      _product(
        id: 'sbx-paramol',
        name: 'بارامول 500 مجم 24 قرص',
        generic: 'باراسيتامول',
        pack: 24,
        strip: 12,
        packPrice: 22,
        packCost: 17.6,
        barcode: '6221025000116',
        batches: [_batch('sbx-b-paramol', 48, far, unitCost: 73.3)],
      ),
      // 10. Fast-moving item (sales history is posted below).
      _product(
        id: 'sbx-omeprazole',
        name: 'أوميبرازول 20 مجم 14 كبسولة',
        generic: 'أوميبرازول',
        pack: 14,
        strip: 7,
        packPrice: 28,
        packCost: 22.4,
        min: 7,
        barcode: '6221025000123',
        batches: [_batch('sbx-b-omeprazole', 112, far, unitCost: 160)],
      ),
    ];
  }

  /// Writes the catalog, a supplier, a purchase invoice and a month of
  /// sales history into [repo] (which must be the local sandbox).
  static Future<void> seed(PharmacyRepository repo, {DateTime? now}) async {
    final today = now ?? DateTime.now();
    await repo.db.transaction(() async {
      for (final p in products(today)) {
        await repo.db.put('product', p);
      }
    });
    await repo.reload();
    await repo.saveSupplier({
      'id': supplierId,
      'name': 'فارما أوفرسيز (تجربة)',
    });
    // Purchase invoice addition: 2 boxes of Concor with a real expiry.
    await repo.receivePurchase({
      'id': repo.uuid(),
      'party_id': supplierId,
      'reference': 'SANDBOX-INV-001',
      'discount_minor': 0,
      'paid_minor': 0,
      'lines': [
        {
          'product_id': 'sbx-concor',
          'quantity': 2,
          'unit_size': 30,
          'bonus': 0,
          'unit_price_minor': 7920,
          'discount_minor': 0,
          'batch_number': 'SBX-CONCOR-2',
          'expiry_date': _d(today.add(const Duration(days: 500))),
        },
      ],
    });
    // Sales history: 7 boxes of Omeprazole sold -> fast-moving item.
    for (var i = 0; i < 7; i++) {
      await repo.postSale(
        id: repo.uuid(),
        lines: const [SaleLine('sbx-omeprazole', 1, 2800, unitSize: 14)],
        invoiceDiscount: 0,
        paid: 2800,
        method: 'cash',
      );
    }
  }
}
