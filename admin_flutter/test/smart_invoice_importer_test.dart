import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/smart_catalog_matcher.dart';
import 'package:admin_flutter/providers/app_provider.dart';
import 'package:admin_flutter/services/invoice_ocr_service.dart';
import 'package:admin_flutter/services/smart_invoice_parser.dart';
import 'package:admin_flutter/views/smart_invoice_importer_screen.dart';

Uint8List _buildMultiSheetXlsx() {
  final archive = Archive();
  void addXml(String path, String xml) {
    final bytes = utf8.encode(xml);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  addXml(
    'xl/workbook.xml',
    '''<?xml version="1.0" encoding="UTF-8"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="Cover" sheetId="1" r:id="rId1"/>
    <sheet name="InvoiceItems" sheetId="2" r:id="rId2"/>
  </sheets>
</workbook>''',
  );

  addXml(
    'xl/_rels/workbook.xml.rels',
    '''<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Target="worksheets/sheet2.xml"/>
</Relationships>''',
  );

  addXml(
    'xl/worksheets/sheet1.xml',
    '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1" t="inlineStr"><is><t>Notes Only</t></is></c></row>
  </sheetData>
</worksheet>''',
  );

  addXml(
    'xl/worksheets/sheet2.xml',
    '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1" t="inlineStr"><is><t>شركة ابن سينا فارما للتوزيع - Ibn Sina Pharma</t></is></c></row>
    <row r="2"><c r="A2" t="inlineStr"><is><t>رقم الفاتورة: IBN-50921</t></is></c></row>
    <row r="3">
      <c r="A3" t="inlineStr"><is><t>اسم الصنف</t></is></c>
      <c r="B3" t="inlineStr"><is><t>الكمية</t></is></c>
      <c r="C3" t="inlineStr"><is><t>البونص</t></is></c>
      <c r="D3" t="inlineStr"><is><t>سعر الجمهور</t></is></c>
      <c r="E3" t="inlineStr"><is><t>الخصم</t></is></c>
      <c r="F3" t="inlineStr"><is><t>التشغيلة</t></is></c>
      <c r="G3" t="inlineStr"><is><t>الصلاحية</t></is></c>
    </row>
    <row r="4">
      <c r="A4" t="inlineStr"><is><t>HIBIOTIC 1GM 16 TAB</t></is></c>
      <c r="B4"><v>10</v></c>
      <c r="C4"><v>2</v></c>
      <c r="D4"><v>200</v></c>
      <c r="E4"><v>20</v></c>
      <c r="F4" t="inlineStr"><is><t>HB991</t></is></c>
      <c r="G4" t="inlineStr"><is><t>09/2028</t></is></c>
    </row>
  </sheetData>
</worksheet>''',
  );

  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  group('SmartInvoiceParser — multi-format & bilingual header detection', () {
    test('skips banner rows, detects distributor & invoice ref in multi-sheet XLSX', () {
      final xlsxBytes = _buildMultiSheetXlsx();
      final doc = SmartInvoiceParser.parseSpreadsheet(
        fileName: 'ibn_sina_invoice.xlsx',
        bytes: xlsxBytes,
      );

      expect(doc.sheets.length, 2);
      expect(doc.activeSheetIndex, 1); // Auto-selects sheet2 with real items
      expect(doc.detectedVendor, contains('Ibn Sina'));
      expect(doc.detectedReference, 'IBN-50921');
      expect(doc.activeSheet!.headerRowIndex, 2); // 0-indexed row 2 (row #3)
      expect(doc.activeRows.length, 1);

      final row = doc.activeRows.single;
      expect(row.itemName, 'HIBIOTIC 1GM 16 TAB');
      expect(row.quantity, 10);
      expect(row.bonus, 2);
      expect(row.publicPrice, 200);
      expect(row.discountPct, 20);
      expect(row.batchNumber, 'HB991');
      expect(row.expiry, '09/2028');
    });

    test('parses messy CSV with Arabic digits, 10+2 bonus shorthand & ignores footer Total', () {
      const csv = '''
شركة فارما أوفرسيز لتوزيع الأدوية,,,
فرع القاهرة - تليفون 19999,,,
الكود,الصنف,الكمية,سعر الجمهور,الصافي,الصلاحية
6221001,PANADOL ADVANCE 24 TAB,١٠+٢,٨٠,٦٤,2028-11
,الاجمالى,12,960,640,
''';
      final doc = SmartInvoiceParser.parseSpreadsheet(
        fileName: 'pharma_overseas.csv',
        bytes: Uint8List.fromList(utf8.encode(csv)),
      );

      expect(doc.detectedVendor, contains('Pharma Overseas'));
      expect(doc.activeRows.length, 1);
      final r = doc.activeRows.single;
      expect(r.code, '6221001');
      expect(r.quantity, 10);
      expect(r.bonus, 2);
      expect(r.publicPrice, 80);
      expect(r.netUnitCost, 64);
      expect(r.expiry, '11/2028');
    });

    test('parses HTML-table .xls export from local makhzan portal', () {
      const htmlXls = '''
<html><body>
<table>
  <tr><td>المتحدة للصيادلة UCP</td></tr>
  <tr><th>الصنف</th><th>المطلوب</th><th>سعر البيع</th></tr>
  <tr><td>CONCOR 5MG 30TAB</td><td>4</td><td>75</td></tr>
</table>
</body></html>
''';
      final doc = SmartInvoiceParser.parseSpreadsheet(
        fileName: 'ucp_export.xls',
        bytes: Uint8List.fromList(utf8.encode(htmlXls)),
      );

      expect(doc.detectedVendor, contains('UCP'));
      expect(doc.activeRows.length, 1);
      expect(doc.activeRows.single.itemName, 'CONCOR 5MG 30TAB');
      expect(doc.activeRows.single.quantity, 4);
      expect(doc.activeRows.single.publicPrice, 75);
    });
  });

  group('SmartCatalogMatcher & Pharmacy Business Logic', () {
    final catalog = <Product>[
      Product({
        'id': 'prod-hibiotic-1g',
        'source_id': '6313',
        'barcode': '622300111222',
        'name': 'HIBIOTIC 1000MG 16TAB',
        'pack_units': 16,
        'price_minor': 1081,
        'pack_price_minor': 17300, // 173.00 EGP
        'batches': <Json>[],
      }),
      Product({
        'id': 'prod-amoxil-500',
        'source_id': '1010',
        'barcode': '622300999001',
        'name': 'AMOXIL 500MG 16CAP',
        'pack_units': 16,
        'price_minor': 300,
        'pack_price_minor': 4800,
        'batches': <Json>[],
      }),
      Product({
        'id': 'prod-acretin-025',
        'source_id': '143',
        'name': 'ACRETIN 0.025% 30GM CREAM',
        'pack_units': 1,
        'price_minor': 3800,
        'pack_price_minor': 3800,
        'batches': <Json>[],
      }),
      Product({
        'id': 'prod-acretin-05',
        'source_id': '144',
        'name': 'ACRETIN 0.05% 30GM CR',
        'pack_units': 1,
        'price_minor': 4300,
        'pack_price_minor': 4300,
        'batches': <Json>[],
      }),
    ];

    test('matches equivalent 1g == 1000mg while blocking dangerous 500mg vs 1g mix-ups', () {
      final matcher = SmartCatalogMatcher(catalog);
      final now = DateTime.utc(2026, 12, 4);

      final rows = matcher.matchExtractedRows(
        const [
          // 1GM should match HIBIOTIC 1000MG 16TAB (Green)
          ExtractedInvoiceRow(
            sourceRowNumber: 1,
            itemName: 'HIBIOTIC 1GM TAB',
            quantity: 10,
            bonus: 2,
            publicPrice: 200.0, // Price increased from 173 -> 200
            discountPct: 20.0, // Net = 160.0
            batchNumber: 'B1',
            expiry: '09/2028',
          ),
          // AMOXIL 1G must NOT auto-match AMOXIL 500MG as Green!
          ExtractedInvoiceRow(
            sourceRowNumber: 2,
            itemName: 'AMOXIL 1G 16 CAPSULES',
            quantity: 5,
            publicPrice: 90.0,
            expiry: '09/2028',
          ),
          // Short-dated ACRETIN 0.05% (within 6 months of Dec 2026 -> 03/2027) with price drop (43 -> 40)
          ExtractedInvoiceRow(
            sourceRowNumber: 3,
            itemName: 'ACRETIN 0.05% 30G CREAM',
            quantity: 3,
            publicPrice: 40.0,
            expiry: '03/2027',
          ),
          // Completely unknown drug -> Blue New Item
          ExtractedInvoiceRow(
            sourceRowNumber: 4,
            itemName: 'NOVELZIME FORTE 50MG SYRUP',
            quantity: 2,
            publicPrice: 115.0,
            expiry: '12/2028',
          ),
        ],
        mode: SmartImportMode.vendorInvoice,
      );

      // Row 0: HIBIOTIC 1GM -> Green Matched, Bonus Effective Cost & Price Increase toggle ON
      expect(rows[0].matchedProduct?.id, 'prod-hibiotic-1g');
      expect(rows[0].currentStatus(SmartImportMode.vendorInvoice, now), SmartRowStatus.matched);
      // Net unit cost = 200 * (1 - 0.20) = 160; Effective cost = (10 * 160) / (10 + 2) = 133.3333
      expect(rows[0].netUnitCost, closeTo(160.0, 0.001));
      expect(rows[0].effectiveUnitCost, closeTo(133.3333, 0.01));
      expect(rows[0].hasPriceChange, isTrue);
      expect(rows[0].updateCatalogPrice, isTrue); // Default ON when higher (200 > 173)

      // Row 1: AMOXIL 1G vs 500MG -> Needs Review (Amber), candidate marked concentrationMismatch
      expect(rows[1].currentStatus(SmartImportMode.vendorInvoice, now), SmartRowStatus.needsReview);
      expect(rows[1].matchedProduct, isNull);
      expect(rows[1].candidates.first.concentrationMismatch, isTrue);

      // Row 2: ACRETIN 0.05% -> exact 0.05% match (not 0.025%), short-dated & price decrease toggle OFF
      expect(rows[2].matchedProduct?.id, 'prod-acretin-05');
      expect(rows[2].isShortDatedAt(now), isTrue);
      expect(rows[2].hasPriceChange, isTrue);
      expect(rows[2].updateCatalogPrice, isFalse); // Default OFF when lower (40 < 43)

      // Row 3: NOVELZIME -> New Item (Blue)
      expect(rows[3].currentStatus(SmartImportMode.vendorInvoice, now), SmartRowStatus.newItem);
    });

    test('flags low Vision OCR confidence as Needs Review (Amber)', () {
      final matcher = SmartCatalogMatcher(catalog);
      final now = DateTime.utc(2026, 12, 4);
      final visionDoc = InvoiceOcrService.fromVisionJson(
        fileName: 'skewed_photo.jpg',
        rawBytes: Uint8List.fromList([0xFF, 0xD8, 0xFF]),
        json: {
          'vendor_name': 'Eva Pharma',
          'invoice_reference': 'EVA-77',
          'invoice_date': '2026-12-04',
          'orientation_degrees': 90,
          'rows': [
            {
              'code': '6313',
              'item_name': 'HIBIOTIC 1000MG 16TAB',
              'quantity': 6,
              'bonus': 0,
              'public_price': 173,
              'discount_pct': 20,
              'net_unit_cost': 138.4,
              'batch_number': 'EV1',
              'expiry': '10/2028',
              'confidence': {
                'item_name': 0.96,
                'quantity': 0.62, // Handwritten smudged qty!
                'bonus': 0.99,
                'public_price': 0.95,
                'discount_pct': 0.90,
                'net_unit_cost': 0.90,
                'batch_number': 0.88,
                'expiry': 0.92,
              },
            },
          ],
        },
      );

      expect(visionDoc.suggestedRotationDegrees, 90);
      final reviewed = matcher.matchExtractedRows(
        visionDoc.activeRows,
        mode: SmartImportMode.vendorInvoice,
      );
      expect(
        reviewed.single.currentStatus(SmartImportMode.vendorInvoice, now),
        SmartRowStatus.needsReview,
      );
    });
  });

  group('PharmacyRepository.commitSmartImport & SQL Migration Contract', () {
    test('imports Nawakes, then Vendor Restock updates stock/price, auto-creates Blue item, clears Nawakes & queues offline', () async {
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 7))),
      );
      final repo = PharmacyRepository(
        db,
        actorId: 'owner-1',
        actorName: 'Dr. Ahmed',
        deviceId: 'win-counter-1',
        counter: true,
        owner: true,
        clock: () => DateTime.utc(2026, 12, 4, 10, 0),
      );
      addTearDown(() async {
        await db.close();
        repo.dispose();
      });

      // Seed 1 existing catalog item
      await repo.saveProduct({
        'id': 'prod-1',
        'source_id': '6313',
        'name': 'HIBIOTIC 1000MG 16TAB',
        'pack_units': 16,
        'price_minor': 1081,
        'pack_price_minor': 17300,
      });

      final matcher = SmartCatalogMatcher(repo.products);

      // Step 1: Import 2 items to Nawakes (Shortages)
      final nawakesRows = matcher.matchExtractedRows(
        const [
          ExtractedInvoiceRow(
            sourceRowNumber: 1,
            code: '6313',
            itemName: 'HIBIOTIC 1000MG 16TAB',
            quantity: 5,
            vendor: 'فارما أوفرسيز - Pharma Overseas',
          ),
          ExtractedInvoiceRow(
            sourceRowNumber: 2,
            code: '9988',
            itemName: 'CARDIXIN 10MG 30TAB',
            quantity: 3,
            publicPrice: 120.0,
            vendor: 'فارما أوفرسيز - Pharma Overseas',
          ),
        ],
        mode: SmartImportMode.nawakes,
      );
      nawakesRows[1].autoCreateNewProduct = true;

      final nawakesRes = await repo.commitSmartImport(
        mode: SmartImportMode.nawakes,
        fileName: 'shortages.xlsx',
        sourceKind: SourceDocumentKind.spreadsheet,
        vendorName: 'فارما أوفرسيز - Pharma Overseas',
        rows: nawakesRows,
      );

      expect(nawakesRes.committedItems, 2);
      expect(nawakesRes.newProductsCreated, 1);
      expect(repo.products.length, 2);
      final openShortages = repo.drafts
          .where((d) => d['type'] == 'shortage_request' && d['fulfilled'] != true)
          .toList();
      expect(openShortages.length, 2);

      // Step 2: Receive Vendor Restock Invoice for HIBIOTIC (with Bonus + Price Increase) + New Item
      final matcher2 = SmartCatalogMatcher(repo.products);
      final invoiceRows = matcher2.matchExtractedRows(
        const [
          ExtractedInvoiceRow(
            sourceRowNumber: 1,
            code: '6313',
            itemName: 'HIBIOTIC 1GM 16 TAB',
            quantity: 10,
            bonus: 2,
            publicPrice: 200.0, // Price increased 173 -> 200
            discountPct: 20.0, // Net = 160 EGP / pack
            batchNumber: 'LOT-2026',
            expiry: '10/2028',
          ),
          ExtractedInvoiceRow(
            sourceRowNumber: 2,
            itemName: 'SUPER-VITA ZINC 20CAP',
            quantity: 4,
            bonus: 0,
            publicPrice: 90.0,
            discountPct: 25.0, // Net = 67.5 EGP / pack
            batchNumber: 'SV-01',
            expiry: '06/2029',
          ),
        ],
        mode: SmartImportMode.vendorInvoice,
      );
      invoiceRows[1].autoCreateNewProduct = true;

      final invRes = await repo.commitSmartImport(
        mode: SmartImportMode.vendorInvoice,
        fileName: 'pharma_overseas_inv.xlsx',
        sourceKind: SourceDocumentKind.spreadsheet,
        vendorName: 'فارما أوفرسيز - Pharma Overseas',
        invoiceReference: 'PHO-2026-991',
        paidMinor: 0,
        rows: invoiceRows,
      );

      expect(invRes.committedItems, 2);
      expect(invRes.newProductsCreated, 1);
      expect(invRes.pricesUpdated, 1);
      expect(invRes.nawakesFulfilled, 1); // HIBIOTIC cleared from Nawakes!
      // Net invoice = 10*160 + 4*67.5 = 1600 + 270 = 1870 EGP = 187000 piastres
      expect(invRes.totalNetMinor, 187000);

      // Verify HIBIOTIC stock = (10 + 2) * 16 = 192 base units & updated pack price = 20000
      final hibiotic = repo.products.firstWhere((p) => p.id == 'prod-1');
      expect(hibiotic.stock, 192);
      expect(hibiotic.priceFor(16), 20000);

      // Verify HIBIOTIC shortage is now fulfilled, leaving only CARDIXIN open
      final remainingShortages = repo.drafts
          .where((d) => d['type'] == 'shortage_request' && d['fulfilled'] != true)
          .toList();
      expect(remainingShortages.length, 1);
      expect(remainingShortages.single['name'], 'CARDIXIN 10MG 30TAB');

      // Verify audit log & offline outbox queue
      expect(repo.invoiceImports.length, 2);
      expect(
        repo.queue.any((q) => (q['command'] as Json)['operation'] == 'smart_invoice_import'),
        isTrue,
      );
    });

    test('migration & Edge Function files exist and define invoice_imports, nawakes, and Gemini schema', () async {
      final mig = File(
        '../supabase/migrations/20261204000000_smart_nawakes_and_vendor_invoice_importer.sql',
      );
      final combined = File('../supabase/all_migrations_combined.sql');
      final edgeFn = File('../supabase/functions/parse-invoice/index.ts');

      expect(await mig.exists(), isTrue);
      expect(await edgeFn.exists(), isTrue);

      final sql = await mig.readAsString();
      final combinedSql = await combined.readAsString();
      final edgeCode = await edgeFn.readAsString();

      expect(sql, contains('pharmacy_private.invoice_imports'));
      expect(sql, contains('pharmacy_private.nawakes'));
      expect(sql, contains("'smart_invoice_import'"));
      expect(sql, contains('public.pharmacy_list_invoice_imports'));
      expect(combinedSql, contains('pharmacy_private.invoice_imports'));

      expect(edgeCode, contains('gemini-2.5-flash'));
      expect(edgeCode, contains('RESPONSE_SCHEMA'));
      expect(edgeCode, contains('confidence'));
    });
  });

  group('SmartInvoiceImporterScreen split-screen widget workflow', () {
    testWidgets('renders split-screen workspace, pastes table via Ctrl+V, approves & commits', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1366, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 11))),
      );
      final repo = PharmacyRepository(
        db,
        actorId: 'owner-ui',
        deviceId: 'win-counter-ui',
        counter: true,
        owner: true,
        clock: () => DateTime.utc(2026, 12, 4, 12, 0),
      );
      await repo.saveProduct({
        'id': 'p-panadol',
        'source_id': '501',
        'name': 'PANADOL EXTRA 24TAB',
        'pack_units': 24,
        'price_minor': 250,
        'pack_price_minor': 6000,
      });

      final session = SessionController()
        ..repository = repo
        ..demo = true;

      addTearDown(() async {
        await db.close();
        repo.dispose();
        session.dispose();
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return <String, dynamic>{
                'text':
                    'اسم الصنف\tالكمية\tالبونص\tسعر الجمهور\tالخصم\tالصلاحية\n'
                    'PANADOL EXTRA 24 TAB\t5\t1\t65\t20\t11/2028\n',
              };
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppProvider()),
            ChangeNotifierProvider.value(value: session),
          ],
          child: const MaterialApp(
            home: SmartInvoiceImporterScreen(
              initialMode: SmartImportMode.vendorInvoice,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Paste Ctrl+V button
      await tester.tap(find.byKey(const ValueKey('smart-import-paste-btn')));
      await tester.pumpAndSettle();

      // Verify extracted row, price alert (`سعر الجمهور اتغير` on row + footer), and commit CTA
      expect(find.textContaining('PANADOL EXTRA 24 TAB'), findsWidgets);
      expect(find.textContaining('سعر الجمهور اتغير'), findsNWidgets(2));

      await tester.tap(find.byKey(const ValueKey('smart-import-commit-btn')));
      await tester.pumpAndSettle();

      // Stock updated: (5 + 1) * 24 = 144 base units, price updated to 65.00 EGP (6500 minor)
      final updated = repo.products.single;
      expect(updated.stock, 144);
      expect(updated.priceFor(24), 6500);
      expect(repo.invoiceImports.length, 1);
    });
  });
}
