import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmacy_rules.dart';
import 'package:admin_flutter/data/sandbox_seed.dart';
import 'package:admin_flutter/data/shortage_report.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';

void main() {
  group('ExpiryParser', () {
    String? iso(Object? v) => ExpiryParser.parse(v?.toString()).iso;

    test('day-first Egyptian dates', () {
      expect(iso('15/03/2027'), '2027-03-15');
      expect(iso('5-3-2027'), '2027-03-05');
      expect(iso('31.12.27'), '2027-12-31');
    });
    test('month/year means the last day of that month', () {
      expect(iso('03/2027'), '2027-03-31');
      expect(iso('2/2028'), '2028-02-29');
      expect(iso('2027/06'), '2027-06-30');
    });
    test('ISO and ISO with time', () {
      expect(iso('2027-01-09'), '2027-01-09');
      expect(iso('2027-01-09T00:00:00'), '2027-01-09');
    });
    test('Excel serial numbers', () {
      expect(iso('46447'), '2027-03-01');
      expect(ExpiryParser.fromExcelSerial(46447)?.iso, '2027-03-01');
    });
    test('Arabic and English month names', () {
      expect(iso('مارس 2027'), '2027-03-31');
      expect(iso('Mar 2027'), '2027-03-31');
      expect(iso('03-Mar-2027'), '2027-03-03');
      expect(iso('يونيو ٢٠٢٧'), '2027-06-30');
    });
    test('missing or garbage expiry is "unknown", never an expired date', () {
      expect(iso(''), isNull);
      expect(iso(null), isNull);
      expect(iso('-'), isNull);
      expect(iso('غير معروف'), isNull);
      expect(iso('31/02/2027'), isNull);
    });
  });

  group('PricingRules', () {
    test('real cost wins', () {
      final e = PricingRules.estimate(unitPriceMinor: 1000, knownUnitCostMinor: 700);
      expect(e.unitCostMinor, 700);
      expect(e.source, CostSource.actual);
      expect(e.source.isEstimate, isFalse);
    });
    test('zero cost falls back to discount', () {
      final e = PricingRules.estimate(
        unitPriceMinor: 1000,
        knownUnitCostMinor: 0,
        discountPct: 25,
      );
      expect(e.unitCostMinor, 750);
      expect(e.source, CostSource.fromDiscount);
      expect(e.source.isEstimate, isTrue);
    });
    test('default margin: 20% local, 15% imported', () {
      expect(PricingRules.estimate(unitPriceMinor: 1000).unitCostMinor, 800);
      expect(
        PricingRules.estimate(unitPriceMinor: 1000, imported: true).unitCostMinor,
        850,
      );
      expect(PricingRules.looksImported('مكملات مستورد', null), isTrue);
    });
    test('no price means unknown, never NaN', () {
      final e = PricingRules.estimate(unitPriceMinor: 0);
      expect(e.source, CostSource.unknown);
      expect(PricingRules.marginPct(0, 0), 0);
      expect(PricingRules.marginPct(double.nan, 10), 0);
      expect(PricingRules.marginPct(1000, 800), closeTo(20, 1e-9));
    });
  });

  group('packsLabel', () {
    test('boxes, strips and units', () {
      expect(packsLabel(52, packUnits: 10, stripUnits: 5), '5 علب + 2 وحدات');
      expect(packsLabel(70, packUnits: 30, stripUnits: 10), '2 علب + 1 شريط');
      expect(packsLabel(10, packUnits: 30, stripUnits: 10), '1 شريط');
      expect(packsLabel(0, packUnits: 30, stripUnits: 10), '0');
      expect(packsLabel(7, packUnits: 1), '7 وحدات');
    });
  });

  group('ShortageRules', () {
    test('classification', () {
      expect(
        ShortageRules.classify(stock: 0, minimum: 5, monthlySales: 0),
        ShortageReason.outOfStock,
      );
      expect(
        ShortageRules.classify(stock: 5, minimum: 5, monthlySales: 0),
        ShortageReason.belowMinimum,
      );
      expect(
        ShortageRules.classify(stock: 10, minimum: 5, monthlySales: 60),
        ShortageReason.fastMoving,
      );
      expect(ShortageRules.classify(stock: 50, minimum: 5, monthlySales: 60), isNull);
    });
    test('suggested order rounds up to whole packs', () {
      final n = ShortageRules.suggestedOrder(
        stock: 0,
        minimum: 5,
        monthlySales: 25,
        packUnits: 10,
      );
      expect(n % 10, 0);
      expect(n, greaterThanOrEqualTo(25));
    });
  });

  group('sandbox ledger (integration)', () {
    late Directory dir;
    late LocalDatabase db;
    late PharmacyRepository repo;
    final now = DateTime(2026, 12, 12, 10);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pharmacy-sbx-');
      db = LocalDatabase(
        NativeDatabase(File('${dir.path}/t.sqlite')),
        Vault(SecretKey(List.filled(32, 9))),
      );
      repo = PharmacyRepository(
        db,
        actorId: 'owner',
        deviceId: 'counter',
        counter: true,
        owner: true,
        clock: () => now,
      );
      await repo.reload();
      await SandboxSeed.seed(repo, now: now);
    });
    tearDown(() async {
      SupabaseService.instance.repository = null;
      repo.dispose();
      await db.close();
      await dir.delete(recursive: true);
    });

    Product p(String id) => repo.productIndex[id]!;

    test('every scenario is seeded with the right status', () {
      expect(p('sbx-panadol-extra').saleStatus(now), SaleStatus.available);
      expect(p('sbx-voltaren').saleStatus(now), SaleStatus.zeroStock);
      expect(p('sbx-nexium').saleStatus(now), SaleStatus.low);
      expect(p('sbx-cetal-syrup').saleStatus(now), SaleStatus.expiredOnly);
      expect(p('sbx-brufen').saleStatus(now), isNot(SaleStatus.expiredOnly));
      // Undated stock is sellable (flagged for review, not blocked).
      final rivo = p('sbx-rivo');
      expect(rivo.undatedUnits, greaterThan(0));
      expect(rivo.saleStatus(now).hardBlocked, isFalse);
      expect(rivo.usable(now), greaterThan(0));
      // Purchase invoice added 2 boxes of Concor.
      expect(p('sbx-concor').stock, 90 + 60);
    });

    test('missing cost is estimated, never zero', () {
      final vitc = p('sbx-vitc');
      expect(vitc.cost, greaterThan(0));
      expect(vitc.costSource.isEstimate, isTrue);
      final antinal = p('sbx-antinal');
      expect(antinal.costSource, CostSource.fromDiscount);
    });

    test('selling one strip deducts 10 units from a 30-unit box', () async {
      final before = p('sbx-concor').stock;
      await repo.postSale(
        id: repo.uuid(),
        lines: const [SaleLine('sbx-concor', 1, 3300, unitSize: 10)],
        invoiceDiscount: 0,
        paid: 3300,
        method: 'cash',
      );
      expect(p('sbx-concor').stock, before - 10);
    });

    test('undated stock sells without an error', () async {
      final before = p('sbx-rivo').stock;
      await repo.postSale(
        id: repo.uuid(),
        lines: const [SaleLine('sbx-rivo', 1, 100)],
        invoiceDiscount: 0,
        paid: 100,
        method: 'cash',
      );
      expect(p('sbx-rivo').stock, before - 1);
    });

    test('expired stock is blocked; zero stock needs "sell anyway"', () async {
      await expectLater(
        repo.postSale(
          id: repo.uuid(),
          lines: const [SaleLine('sbx-cetal-syrup', 1, 100)],
          invoiceDiscount: 0,
          paid: 100,
          method: 'cash',
        ),
        throwsA(anything),
      );
      await expectLater(
        repo.postSale(
          id: repo.uuid(),
          lines: const [SaleLine('sbx-voltaren', 1, 270)],
          invoiceDiscount: 0,
          paid: 270,
          method: 'cash',
        ),
        throwsA(anything),
      );
      final doc = await repo.postSale(
        id: repo.uuid(),
        lines: const [SaleLine('sbx-voltaren', 1, 270, overrideStock: true)],
        invoiceDiscount: 0,
        paid: 270,
        method: 'cash',
      );
      final line = (doc['lines'] as List).single as Map;
      expect(line['stock_override'], isTrue);
    });

    test('shortage report explains every reason', () {
      final rows = ShortageReport.build(
        products: repo.products,
        documents: repo.documents,
        now: now,
      );
      final byId = {for (final r in rows) r.product.id: r};
      expect(byId['sbx-voltaren']!.line.reason, ShortageReason.outOfStock);
      expect(byId['sbx-nexium']!.line.reason, ShortageReason.belowMinimum);
      expect(byId['sbx-omeprazole']!.line.reason, ShortageReason.fastMoving);
      expect(byId.containsKey('sbx-panadol-extra'), isFalse);
      expect(ShortageReport.whatsappOrder(rows), contains('فولتارين'));
      expect(ShortageReport.excelOrder(rows).trim().split('\n').length, rows.length + 1);
    });

    test('alternatives come from the same active ingredient', () async {
      SupabaseService.instance.repository = repo;
      final inventory = InventoryProvider();
      await inventory.loadMedicines();
      final cetal = inventory.byId('sbx-cetal-syrup')!;
      final subs = inventory.findSubstitutes(cetal).map((m) => m.id).toList();
      expect(subs, containsAll(['sbx-abimol', 'sbx-paramol', 'sbx-panadol-extra']));
      // Sellable alternatives come first.
      expect(inventory.byId(subs.first)!.saleStatus.hardBlocked, isFalse);
      inventory.dispose();
    });

    test('barcode scan finds the sandbox item', () async {
      SupabaseService.instance.repository = repo;
      final inventory = InventoryProvider();
      await inventory.loadMedicines();
      final hits = inventory.searchAll(SandboxSeed.scanBarcode);
      expect(hits.first.id, 'sbx-panadol-extra');
      inventory.dispose();
    });
  });
}
