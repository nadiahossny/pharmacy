import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/catalog_search.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/import_service.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_preview.dart';
import 'package:admin_flutter/data/product_movement.dart';
import 'package:admin_flutter/data/sale_discount.dart';
import 'package:admin_flutter/providers/pos_provider.dart';
import 'package:admin_flutter/providers/inventory_provider.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/services/report_export.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('source row numbers survive omitted blank Excel rows', () async {
    final archive = Archive();
    final xml = utf8.encode(
      '<worksheet><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>ID</t></is></c><c r="B1" t="inlineStr"><is><t>Name</t></is></c><c r="C1" t="inlineStr"><is><t>SalesPrice</t></is></c><c r="D1" t="inlineStr"><is><t>Qnt</t></is></c></row><row r="4"><c r="A4"><v>1060</v></c><c r="B4" t="inlineStr"><is><t>AUGMENTIN</t></is></c><c r="C4"><v>210</v></c><c r="D4"><v>1.5</v></c></row></sheetData></worksheet>',
    );
    archive.addFile(ArchiveFile('xl/worksheets/sheet1.xml', xml.length, xml));
    final report = await PharmaflyPreview.parse(
      'source.xlsx',
      Uint8List.fromList(ZipEncoder().encode(archive)),
    );
    expect(report.rows.length, 1);
    expect(report.sourceRow(0), 4);
    expect(report.rows.single[0], '1060');
  });
  test(
    'blank worksheet tabs are ignored while multiple populated sheets require selection',
    () {
      final archive = Archive();
      void sheet(int n, String cells) {
        final xml = utf8.encode(
          '<worksheet><sheetData>$cells</sheetData></worksheet>',
        );
        archive.addFile(
          ArchiveFile('xl/worksheets/sheet$n.xml', xml.length, xml),
        );
      }

      sheet(
        1,
        '<row><c r="A1" t="inlineStr"><is><t>Code</t></is></c></row><row><c r="A2" t="inlineStr"><is><t>0001060</t></is></c></row>',
      );
      sheet(2, '<row/>');
      sheet(3, '');
      expect(
        ImportService.read(
          'tabs.xlsx',
          Uint8List.fromList(ZipEncoder().encode(archive)),
        )[1][0],
        '0001060',
      );
      sheet(4, '<row><c r="A1"><v>1</v></c></row>');
      expect(
        () => ImportService.read(
          'ambiguous.xlsx',
          Uint8List.fromList(ZipEncoder().encode(archive)),
        ),
        throwsArgumentError,
      );
    },
  );
  test(
    'large preview batches retain rows and checksum identity without posting',
    () async {
      final bytes = Uint8List.fromList(
        utf8.encode(
          'ID,Name,Sales Price,Packs,Units\n${List.generate(6001, (i) => '$i,Item $i,10,1,0').join('\n')}',
        ),
      );
      final report = await PharmaflyPreview.parse('stock.csv', bytes);
      final again = await PharmaflyPreview.parse('stock.csv', bytes);
      expect(report.rows.length, 6001);
      expect(report.id, again.id);
      expect((report.data['checksum'] as String).length, 64);
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 2))),
      );
      await PharmaflyPreview.saveLocal(db, report);
      await PharmaflyPreview.saveLocal(db, again);
      expect((await PharmaflyPreview.loadLocal(db)).length, 1);
      expect(await db.queue(), isEmpty);
      expect(await db.list('product'), isEmpty);
      await db.close();
    },
  );
  test(
    'cross-report quantities group batches by code and keep monthly expiry unresolved',
    () {
      LegacyReport report(String kind, List<List<String>> rows) =>
          LegacyReport({
            'id': kind,
            'kind': kind,
            'name': kind,
            'headers': <String>[],
            'rows': rows,
          });
      final issues = PharmaflyPreview.reconcile([
        report('catalog', [
          ['1', 'A', '10', '', '', '', '', '', '2', '', '', '', ''],
          ['2', 'B', '10', '', '', '', '', '', '3', '', '', '', ''],
        ]),
        report('stock', [
          ['1', 'A', '10', '1', '1'],
          ['2', 'B', '10', '1', '0'],
        ]),
        report('expiry', [
          ['1', 'A', '', '10', '2027/01', '1', '0'],
          ['1', 'A', '', '10', '2027/08', '0', '1'],
          ['2', 'B', '', '10', '2027/09', '0', '1'],
        ]),
      ]);
      expect(issues.where((i) => i['type'] == 'quantity').length, 1);
      expect(issues.firstWhere((i) => i['type'] == 'quantity')['code'], '2');
      expect(issues.where((i) => i['type'] == 'price'), isNotEmpty);
    },
  );
  test('Arabic report PDF builds with the bundled font', () async {
    final bytes = await ReportExport.pdf(
      'اختبار تقرير النواقص',
      ['الصنف', 'الموجود', 'المطلوب'],
      [
        ['AUGMENTIN 1G 14TAB', '1 علبة + 1 جزء', '2.5'],
      ],
    );
    expect(utf8.decode(bytes.take(4).toList()), '%PDF');
    expect(bytes.length, greaterThan(2000));
    await Directory('build/review/daily-workflow').create(recursive: true);
    await File(
      'build/review/daily-workflow/shortages-print-test.pdf',
    ).writeAsBytes(bytes);
  });
  test(
    'search ranks exact codes and names, supports disjoint words and Arabic variants',
    () {
      final search = CatalogSearch([
        {
          'id': 'a',
          'source_id': '1060',
          'name': 'AUGMENTIN 1G 14TAB',
          'name_ar': 'أوجمنتين',
          'barcode': '622001',
        },
        {'id': 'b', 'name': 'AUGMENTIN 625MG 14TAB'},
        {
          'id': 'c',
          'name': 'Alternative',
          'aliases': ['AUGMENTIN 1G'],
        },
      ]);
      expect(search.search('14tab 1g'), ['a']);
      expect(search.search('1060'), ['a']);
      expect(search.search('١٠٦٠'), ['a']);
      expect(search.search('اوجمنتين'), ['a']);
      expect(search.search('622001\u200f'), ['a']);
      expect(search.search('AUGMENTIN 1G'), ['a', 'c']);
    },
  );
  test('22k catalog search stays below 200ms after indexing', () {
    final search = CatalogSearch(
      List.generate(
        22644,
        (i) => {
          'id': 'p$i',
          'source_id': '$i',
          'name': 'Medicine ${i % 100} 500MG pack $i',
          'name_ar': 'صنف رقم $i',
          'barcode': '622$i',
        },
      ),
    );
    search.search('Medicine 500MG');
    final times = <int>[];
    for (var i = 0; i < 5; i++) {
      final clock = Stopwatch()..start();
      expect(search.search('500MG 123').isNotEmpty, true);
      times.add(clock.elapsedMicroseconds);
    }
    expect(times.reduce((a, b) => a < b ? a : b), lessThan(200000));
  });
  test(
    'percentage discounts round once in piastres and reject invalid values',
    () {
      expect(SaleDiscount.fromInput(DiscountMode.percent, '12.5').on(999), 125);
      expect(SaleDiscount.fromInput(DiscountMode.amount, '1.25').on(999), 125);
      expect(
        () => SaleDiscount.fromInput(DiscountMode.percent, '100.01'),
        throwsArgumentError,
      );
      expect(
        () => SaleDiscount.fromInput(DiscountMode.amount, '1.234'),
        throwsArgumentError,
      );
      expect(
        () => const SaleDiscount(value: 1000).on(999),
        throwsArgumentError,
      );
    },
  );
  test(
    'line and invoice percent discounts recompute on quantity and persist as exact amounts',
    () async {
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 8))),
      );
      final repo = PharmacyRepository(
        db,
        actorId: 'owner',
        deviceId: 'counter',
        counter: true,
        owner: true,
      );
      SupabaseService.instance.repository = repo;
      final pos = PosProvider()
        ..addManualItem(
          name: 'Unlisted',
          price: 10,
          quantity: 2,
          reason: 'No catalog item',
        );
      pos.setItemDiscount(
        0,
        SaleDiscount.fromInput(DiscountMode.percent, '10'),
      );
      pos.setInvoiceDiscount(
        SaleDiscount.fromInput(DiscountMode.percent, '10'),
      );
      expect(pos.cart.single.lineDiscount, 2);
      expect(pos.discount, 1.8);
      expect(pos.grandTotal, 16.2);
      pos.updateQuantity(0, 3);
      expect(pos.cart.single.lineDiscount, 3);
      expect(pos.discount, 2.7);
      expect(pos.grandTotal, 24.3);
      pos.setReceivedAmount(24.3);
      final inventory = InventoryProvider();
      final order = await pos.completeSale(
        inventoryProvider: inventory,
        pharmacyName: 'test',
        pharmacyPhone: '',
        pharmacyAddress: '',
        currency: 'EGP',
        printReceipt: false,
      );
      expect(order, isNotNull);
      expect(repo.documents.single['total_minor'], 2430);
      expect(repo.documents.single['discount_minor'], 270);
      expect(
        (repo.documents.single['lines'] as List).single['discount_minor'],
        300,
      );
      await inventory.loadMedicines();
      inventory.dispose();
      SupabaseService.instance.repository = null;
      pos.dispose();
      repo.dispose();
      await db.close();
    },
  );
  test(
    'shared document movements survive reload, include returns and count adjustments',
    () {
      final p = Product({
        'id': 'p',
        'name': 'Test',
        'pack_units': 2,
        'batches': [
          {'id': 'b', 'quantity': 13},
        ],
      });
      final docs = <Json>[
        {
          'id': 'in',
          'type': 'stock_receipt',
          'at': '2026-10-01T10:00:00Z',
          'product_id': 'p',
          'quantity': 10,
          'unit_size': 2,
        },
        {
          'id': 'sale',
          'type': 'sale',
          'at': '2026-10-02T10:00:00Z',
          'lines': [
            {'product_id': 'p', 'quantity': 4, 'unit_size': 2},
          ],
        },
        {
          'id': 'return',
          'type': 'customer_return',
          'at': '2026-10-03T10:00:00Z',
          'original_id': 'sale',
          'line_index': 0,
          'quantity': 2,
          'saleable': true,
        },
        {
          'id': 'quarantine',
          'type': 'customer_return',
          'at': '2026-10-04T10:00:00Z',
          'original_id': 'sale',
          'line_index': 0,
          'quantity': 1,
          'saleable': false,
        },
        {
          'id': 'count',
          'type': 'stock_adjustment',
          'at': '2026-10-05T10:00:00Z',
          'product_id': 'p',
          'before_quantity': 14,
          'counted_quantity': 13,
        },
        {
          'id': 'summary',
          'type': 'historical_archive',
          'at': '2024-01-01',
          'total_minor': 1000,
        },
      ];
      final result = ProductMovement.rows(p, docs);
      expect(result.map((r) => r['delta']), [20, -8, 2, 0, -1]);
      expect(result.map((r) => r['balance']), [20, 12, 14, 14, 13]);
      final filtered = ProductMovement.rows(
        p,
        docs,
        from: DateTime.utc(2026, 10, 3),
      );
      expect(filtered.first['before'], 12);
      expect(filtered.last['balance'], 13);
    },
  );
  test('CSV escapes formula text without changing numeric quantities', () {
    final text = utf8.decode(
      ReportExport.csv(
        ['Name', 'Qty'],
        [
          ['=HYPERLINK(1)', '-2'],
          ['Normal', '1.5'],
        ],
      ),
    );
    expect(text, contains("'=HYPERLINK(1)"));
    expect(text, contains('-2'));
    expect(text, contains('1.5'));
  });
  final fixtureRoot = Platform.environment['PHARMAFLY_FIXTURES'];
  test(
    'real seven reports: empty tabs, exact counts, 14 stock discrepancies, no posting',
    () async {
      final names = [
        'asnaf matba3etsh mn 90 youm.xlsx',
        'el mabee3at bta3et mn 2024 le 2026.xlsx',
        'takreer el asnaf.xlsx',
        'takreer el nawa2es.xlsx',
        'takreer enteha2 el sala7eiia.xlsx',
        'takrer moshtaraiat.xlsx',
        'tkreer el makhzoon.xlsx',
      ];
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 9))),
      );
      final reports = <LegacyReport>[];
      for (final name in names) {
        final r = await PharmaflyPreview.parse(
          name,
          await File(
            '${fixtureRoot!.replaceAll(RegExp(r'[/\\]+$'), '')}/$name',
          ).readAsBytes(),
        );
        reports.add(r);
        await PharmaflyPreview.saveLocal(db, r);
      }
      await PharmaflyPreview.saveLocal(db, reports.first);
      expect((await PharmaflyPreview.loadLocal(db)).length, 7);
      expect(reports.map((r) => r.rows.length), [
        424,
        44669,
        22644,
        5705,
        1994,
        24516,
        1624,
      ]);
      final issues = PharmaflyPreview.reconcile(
        reports,
        now: DateTime(2026, 10, 26),
      );
      final reviewDir = Directory('build/review/original-data');
      await reviewDir.create(recursive: true);
      final catalog = reports.firstWhere(
        (r) => r.kind == LegacyReportKind.catalog,
      );
      final search = CatalogSearch(
        catalog.rows.map(
          (r) => {
            'id': PharmaflyPreview.clean(r[0]),
            'source_id': PharmaflyPreview.clean(r[0]),
            'name': r[1],
            'barcode': r[12],
          },
        ),
      );
      final queryTimes = <String, int>{};
      for (final query in ['AUGMENTIN', '14TAB 1G', '1060']) {
        final clock = Stopwatch()..start();
        expect(search.search(query), isNotEmpty);
        queryTimes[query] = clock.elapsedMicroseconds;
        expect(queryTimes[query], lessThan(200000));
      }
      final barcodeRow = catalog.rows.firstWhere(
        (r) => r[12].trim().isNotEmpty,
      );
      expect(
        search.search(barcodeRow[12]),
        contains(PharmaflyPreview.clean(barcodeRow[0])),
      );
      final stock = reports.firstWhere((r) => r.kind == LegacyReportKind.stock);
      final expiry = reports.firstWhere(
        (r) => r.kind == LegacyReportKind.expiry,
      );
      final parts = {
        for (final row in catalog.rows) PharmaflyPreview.clean(row[0]): row[8],
      };
      List<int> sourceRows(LegacyReport report, String code) => [
        for (var i = 0; i < report.rows.length; i++)
          if (PharmaflyPreview.clean(report.rows[i][0]) == code)
            report.sourceRow(i),
      ];
      final differences = [
        for (final issue in issues.where((i) => i['type'] == 'quantity'))
          {
            ...issue,
            'parts_per_pack': parts[issue['code']],
            'difference_parts': issue['expiry'] == null
                ? null
                : (issue['stock'] as num) - (issue['expiry'] as num),
            'stock_rows': sourceRows(stock, issue['code'] as String),
            'expiry_rows': sourceRows(expiry, issue['code'] as String),
          },
      ];
      final issueCounts = <String, int>{};
      for (final issue in issues) {
        final type = issue['type'] as String;
        issueCounts[type] = (issueCounts[type] ?? 0) + 1;
      }
      final summary = {
        'source_directory': fixtureRoot,
        'reports': [
          for (final report in reports)
            {
              'file': report.name,
              'kind': report.kind.name,
              'rows': report.rows.length,
              'checksum': report.data['checksum'],
            },
        ],
        'issue_counts': issueCounts,
        'actual_catalog_search_microseconds': queryTimes,
        'quantity_differences': differences,
        'outbox_rows': (await db.queue()).length,
        'posted_products': (await db.list('product')).length,
        'posted_documents': (await db.list('document')).length,
      };
      await File(
        '${reviewDir.path}/summary.json',
      ).writeAsString(const JsonEncoder.withIndent('  ').convert(summary));
      await File('${reviewDir.path}/quantity-differences.csv').writeAsBytes(
        ReportExport.csv(
          [
            'Code',
            'Product',
            'Parts per pack',
            'Stock parts',
            'Expiry parts',
            'Stock minus expiry parts',
            'Stock Excel rows',
            'Expiry Excel rows',
          ],
          [
            for (final d in differences)
              [
                '${d['code']}',
                '${d['name']}',
                '${d['parts_per_pack']}',
                '${d['stock']}',
                '${d['expiry'] ?? 'Not listed'}',
                '${d['difference_parts'] ?? ''}',
                (d['stock_rows'] as List).join(', '),
                (d['expiry_rows'] as List).join(', '),
              ],
          ],
        ),
      );
      await File('${reviewDir.path}/all-review-issues.csv').writeAsBytes(
        ReportExport.csv(
          ['Type', 'Code', 'Product or report', 'Source row', 'Review note'],
          [
            for (final issue in issues)
              [
                '${issue['type']}',
                '${issue['code']}',
                '${issue['name']}',
                '${issue['row'] ?? ''}',
                '${issue['detail']}',
              ],
          ],
        ),
      );
      expect(issues.where((i) => i['type'] == 'quantity').length, 14);
      expect(issues.where((i) => i['type'] == 'date').length, 3);
      expect(issues.where((i) => i['negative_stock'] == true).length, 3);
      expect(issues.where((i) => i['manual_placeholder'] == true).length, 1);
      final sales = reports.firstWhere((r) => r.kind == LegacyReportKind.sales);
      expect(sales.rows.first[7], '2024-10-01');
      expect(sales.rows.first[8], '00:41:00');
      expect((sales.data['excel_date_cells'] as Map)['H2'], '45566');
      expect(
        issues.where((i) => i['type'] == 'date' && i['name'] == sales.name),
        isEmpty,
      );
      expect(
        issues
            .where((i) => i['type'] == 'quantity')
            .every((i) => i['expiry'] == null),
        isTrue,
      );
      expect(
        reports
            .firstWhere((r) => r.kind == LegacyReportKind.expiry)
            .rows
            .first[4],
        '2027/01',
      );
      expect(await db.queue(), isEmpty);
      expect(await db.list('product'), isEmpty);
      expect(await db.list('document'), isEmpty);
      await db.close();
    },
    skip: fixtureRoot == null
        ? 'Set PHARMAFLY_FIXTURES to the provided report directory'
        : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
