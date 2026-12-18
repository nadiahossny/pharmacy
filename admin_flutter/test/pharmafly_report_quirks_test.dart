import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/data/catalog_search.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_importer.dart';
import 'package:admin_flutter/services/smart_invoice_parser.dart';
import 'package:admin_flutter/views/pharmafly_import_screen.dart';

/// Fixtures mirror the quirks of the real PharmaFly exports
/// (takreer el asnaf / tkreer el makhzoon / enteha2 el sala7eiia /
/// el nawa2es / moshtaraiat) as read from the pharmacy's own files.
void main() {
  Future<(LocalDatabase, PharmacyRepository)> openRepo() async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 7))),
    );
    final repo = PharmacyRepository(
      db,
      actorId: 'mgr-1',
      actorEmail: 'manager@pharmacy.com',
      actorName: 'Manager',
      deviceId: 'dev-1',
      counter: true,
      owner: true,
      clock: () => DateTime(2026, 12, 11, 10),
    );
    await repo.reload();
    return (db, repo);
  }

  Uint8List csv(String text) => Uint8List.fromList(utf8.encode(text));
  const rlm = '‏';

  test('asnaf + makhzoon skip the "مبيعات غير مكودة" placeholder and clean RTL barcodes', () async {
    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });

    final items = await PharmaflyImporter.importFile(
      fileName: 'takreer el asnaf.csv',
      bytes: csv(
        'كود,اسم الصنف,سعر البيع,اسم المورد,نسبة الخصم,خصم اضافى,الضريبة,تصنيف الصنف,عدد الاجزاء,الرصيد الحالى,متوسط التكلفة,%متوسط التكلفة,الباركود الدولى\n'
        '1,مبيعات غير مكودة,0,مورد غير معروف,0,0,0,TABLETS + CAPSULES,1,12028:0$rlm,0,100,\n'
        '2,KETOFAN 50MG 20CAP.,20,AMRIYA - العامرية,20,0,0,TABLETS + CAPSULES,2,3:1$rlm,12.2,39,6221076020165$rlm\n'
        '53,555 COLOGNE 200ML,12.25,Shaprawishy,34.694,0,0,COSMETIC,1,0:0$rlm,8,34.69, 6224008838159$rlm\n'
        '54,555 COLOGNE SPRAY,11.75,Shaprawishy,12,0,0,COSMETIC,1,-1:0$rlm,10.34,12,62250003885 6 7$rlm',
      ),
      repo: repo,
    );
    expect(items.entityType, PharmaflyEntityType.items);
    expect(items.importedCount, 3);
    expect(items.skippedCount, 1);
    expect(items.errors, isEmpty);
    expect(repo.products.any((p) => p.data['source_id'] == '1'), isFalse);

    String barcodeOf(String code) =>
        '${repo.products.firstWhere((p) => p.data['source_id'] == code).data['barcode']}';
    expect(barcodeOf('2'), '6221076020165');
    expect(barcodeOf('53'), '6224008838159');
    expect(barcodeOf('54'), '6225000388567');
    expect(
      repo.products.firstWhere((p) => p.data['source_id'] == '2').stock,
      7,
    );
    // Negative PharmaFly balances never become negative stock.
    expect(
      repo.products.firstWhere((p) => p.data['source_id'] == '54').stock,
      0,
    );

    final stock = await PharmaflyImporter.importFile(
      fileName: 'tkreer el makhzoon.csv',
      bytes: csv(
        'ID,Name,Sales Price,Packs,Units,Primary Vendor,Category,Sales Value,Cost Value,Average Profit,نسبة المكسب,اخر مورد,المخزن\n'
        '1,مبيعات غير مكودة,0,12028,0,مورد غير معروف,TABLETS + CAPSULES,0,0,0,0,IBN,Main\n'
        '2,KETOFAN 50MG 20CAP.,20,4,0,AMRIYA,TABLETS + CAPSULES,80,48.8,31.2,39,PHO,Main',
      ),
      repo: repo,
    );
    expect(stock.entityType, PharmaflyEntityType.stock);
    expect(stock.skippedCount, 1);
    expect(stock.updatedCount, 1);
    expect(repo.products.any((p) => p.data['source_id'] == '1'), isFalse);
  });

  test('real typos: absurd costs, negative discounts and oversold stock never reach reports', () async {
    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });
    // Rows copied from the pharmacy's own takreer el asnaf / tkreer el makhzoon.
    await PharmaflyImporter.importFile(
      fileName: 'takreer el asnaf.csv',
      bytes: csv(
        'كود,اسم الصنف,سعر البيع,اسم المورد,نسبة الخصم,خصم اضافى,الضريبة,تصنيف الصنف,عدد الاجزاء,الرصيد الحالى,متوسط التكلفة,%متوسط التكلفة,الباركود الدولى\n'
        '33614,OLOPALITE EYE DROPS,18.6,Pharmaoverseas,20,0,0,Drops eye-ear-nasal-oral,1,0:0$rlm,41008,-220380,\n'
        '33299,GANTOLIEF 50MG,60,Pharmaoverseas,-103266.667,0,0,TABLETS + CAPSULES,3,0:2$rlm,42,30,\n'
        '33631,DANSET 8MG,53,Pharmaoverseas,20,0,0,TABLETS + CAPSULES,3,-1:0$rlm,42.4,20,\n'
        '2,KETOFAN 50MG 20CAP.,20,AMRIYA,20,0,0,TABLETS + CAPSULES,2,3:1$rlm,12.2,39,',
      ),
      repo: repo,
    );
    await PharmaflyImporter.importFile(
      fileName: 'tkreer el makhzoon.csv',
      bytes: csv(
        'ID,Name,Sales Price,Packs,Units,Primary Vendor,Category,Sales Value,Cost Value,Average Profit,نسبة المكسب,اخر مورد,المخزن\n'
        '33299,GANTOLIEF 50MG,60,0,2,Pharmaoverseas,TABLETS + CAPSULES,40,41346.67,-41306.67,-103266.67,PHO,Main\n'
        '33631,DANSET 8MG,53,-3,0,Pharmaoverseas,TABLETS + CAPSULES,-159,-127.2,-31.8,20,PHO,Main\n'
        '2,KETOFAN 50MG 20CAP.,20,3,1,AMRIYA,TABLETS + CAPSULES,70,42.7,27.3,39,PHO,Main',
      ),
      repo: repo,
    );
    Product byCode(String c) =>
        repo.products.firstWhere((p) => p.data['source_id'] == c);

    // Cost 41,008 for an 18.60 item: estimated from the 20% discount, and the
    // raw average cost is not kept for the stock report.
    final olopalite = byCode('33614');
    expect(olopalite.cost, closeTo(1488, 1));
    expect(olopalite.data.containsKey('avg_cost'), isFalse);
    expect(olopalite.avgCost, closeTo(14.88, 0.01));

    // Cost value 41,346.67 for 2 units worth 40: estimated, raw values dropped.
    final gantolief = byCode('33299');
    expect(gantolief.stock, 2);
    expect(gantolief.cost, lessThan(gantolief.price));
    expect(gantolief.data.containsKey('cost_value'), isFalse);
    expect(gantolief.data.containsKey('average_profit'), isFalse);
    expect(gantolief.data.containsKey('profit_percent'), isFalse);
    // Discount -103266.667% is a typo, never stored.
    expect(gantolief.data.containsKey('discount_pct'), isFalse);
    expect(gantolief.discountPct, 0);

    // Oversold (-3 packs): 0 on hand, and no negative sales/cost values.
    final danset = byCode('33631');
    expect(danset.stock, 0);
    expect(danset.data.containsKey('sales_value'), isFalse);
    expect(danset.data.containsKey('cost_value'), isFalse);

    // Normal rows keep the report's exact figures.
    final ketofan = byCode('2');
    expect(ketofan.data['cost_value'], 42.7);
    expect(ketofan.data['avg_cost'], 12.2);
    expect(ketofan.data['discount_pct'], 20);
  });

  test('expiry year typos like 2209/12 stay "needs review", never a far-future date', () {
    final e = PharmaflyImporter.normalizeExpiry('2209/12');
    expect(e.isoDate, isNull);
    expect(e.actualExpiry, '2209/12');
  });

  test('expiry YYYY/MM becomes the last day of the month so FEFO accepts the batch', () async {
    expect(
      PharmaflyImporter.normalizeExpiry('2027/01'),
      (actualExpiry: '2027/01', isoDate: '2027-01-31'),
    );
    expect(PharmaflyImporter.normalizeExpiry('2028/02$rlm').isoDate, '2028-02-29');
    expect(PharmaflyImporter.normalizeExpiry('2027/11').isoDate, '2027-11-30');

    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });
    await PharmaflyImporter.importFile(
      fileName: 'takreer el asnaf.csv',
      bytes: csv(
        'كود,اسم الصنف,سعر البيع,عدد الاجزاء,الرصيد الحالى\n'
        '36587,"1,2,3 EXTRA",50,2,1:1',
      ),
      repo: repo,
    );
    final res = await PharmaflyImporter.importFile(
      fileName: 'takreer enteha2 el sala7eiia.csv',
      bytes: csv(
        'ID,اسم الصنف,اسم الصنف التفصيلى,سعر البيع,الصلاحية الفعلية,العبوات,الوحدات,القيمة,المورد الأساسى,فئة التصنيف,المخزن,الصلاحية الافتراضية\n'
        '36587,"1,2,3 EXTRA",,50,2027/01,1,0,50,Pharmaoverseas,TABLETS + CAPSULES,Main,2027/01\n'
        '36587,"1,2,3 EXTRA",,50,2027/08,0,1,25,Pharmaoverseas,TABLETS + CAPSULES,Main,2027/08',
      ),
      repo: repo,
    );
    expect(res.errors, isEmpty);
    final batches = repo.products.single.batches;
    expect(batches.map((b) => b['expiry_date']), ['2027-01-31', '2027-08-31']);
    expect(batches.map((b) => b['quantity']), [2, 1]);
    expect(repo.products.single.stock, 3);
  });

  test('asnaf matba3etsh mn 90 youm is skipped, never imported as stock', () async {
    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });
    await expectLater(
      PharmaflyImporter.importFile(
        fileName: 'asnaf matba3etsh mn 90 youm.csv',
        bytes: csv(
          'ID,Name,SalesPrice,Qnt,القيمة,المورد,فئة التصنيف\n'
          '36587,1 2 3 EXTRA,50,1.5,75,PHO,TABLETS',
        ),
        repo: repo,
      ),
      throwsA(isA<PharmaflySkipped>()),
    );
    expect(repo.products, isEmpty);
  });

  test('nawa2es: blank/Unnamed spacer columns are ignored and it is never posted as catalog', () async {
    const header = [
      'Unnamed: 0',
      'الكود',
      'الاسم',
      'المطلوب',
      'ط',
      'السعر',
      'Unnamed: 6',
      'الموجود',
      'المتوسط',
      'المورد',
      'ملاحظات',
      'ن',
      'اخر شراء',
      'نسبة خصم اخر شراء',
      '',
    ];
    expect(PharmaflyImporter.detect(header), isNull);
    expect(PharmaflyImporter.mapHeaders(header, PharmaflyEntityType.items).values,
        isNot(contains(0)));

    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });
    final file = csv(
      '${header.join(',')}\n'
      ',35560,CLAVIMOX 642.9MG/5ML,3,,89,,0,3,PHO,,,MODR,0.3,\n'
      ',16011,ANTOPRAL 40MG 14TAB,13.5,,126,,4.5,18,NOV,,,TREE,0.38,',
    );
    await expectLater(
      PharmaflyImporter.importFile(
        fileName: 'takreer el nawa2es.csv',
        bytes: file,
        repo: repo,
      ),
      throwsA(isA<PharmaflySkipped>()),
    );
    expect(repo.products, isEmpty);

    final parsed = SmartInvoiceParser.parseSpreadsheet(
      fileName: 'takreer el nawa2es.csv',
      bytes: file,
    );
    final sheet = parsed.sheets.single;
    expect(sheet.columnMapping['code'], 1);
    expect(sheet.columnMapping['item_name'], 2);
    expect(sheet.columnMapping['quantity'], 3);
    expect(sheet.columnMapping['public_price'], 5);
    expect(sheet.columnMapping['vendor'], 9);
    expect(sheet.columnMapping.values, isNot(contains(0)));
    expect(sheet.columnMapping.values, isNot(contains(6)));
    final rows = sheet.extractedRows;
    expect(rows.length, 2);
    expect(rows.first.code, '35560');
    expect(rows.last.quantity, 13.5);
    expect(rows.first.discountPct, 30);
  });

  test('moshtaraiat imports both مشتريات and مرتجعات as header-only archive records', () async {
    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });
    final res = await PharmaflyImporter.importFile(
      fileName: 'takrer moshtaraiat.csv',
      bytes: csv(
        'رقم الفاتورة,تاريخ الفاتورة,العملية,اسم المورد,المجموع المطبوع,1% ضريبة,اول ادخال للفاتورة كان بواسطة,اخر تعديل للفاتورة بواسطة\n'
        '3,2014-11-13,مشتريات,صيدلية د.حسنى محمد على,5045.16,49.665,,\n'
        '~36985,2017-02-18,مرتجعات,صيدلية د.حسنى محمد على,0,0,,\n'
        '~29584,2019-03-04,مرتجعات,دريم لتجارة وتوزيع الادوية,-116.91,0,,',
      ),
      repo: repo,
    );
    expect(res.entityType, PharmaflyEntityType.purchases);
    expect(res.importedCount, 3);
    expect(res.errors, isEmpty);
    final docs = repo.documents.where((d) => d['type'] == 'pharmafly_purchase').toList();
    expect(docs.length, 3);
    expect(docs.every((d) => d['archive'] == true && d['lines'] == null), isTrue);
    final ret = docs.firstWhere((d) => d['invoice_number'] == '~29584');
    expect(ret['is_return'], isTrue);
    expect(ret['operation_type'], 'مرتجعات');
    expect(ret['printed_total'], -116.91);
    expect(ret['invoice_date'], '2019-03-04');
    expect(docs.firstWhere((d) => d['invoice_number'] == '3')['is_return'], isFalse);
    // Archive purchases never move stock.
    expect(repo.products, isEmpty);
  });

  test('USB scanner input matches barcode, spaced barcode and aliases exactly first', () {
    final search = CatalogSearch([
      {'id': 'a', 'name': 'PANADOL 500', 'barcode': '6221000000017', 'aliases': ['6221000000999']},
      {'id': 'b', 'name': 'PANADOL EXTRA 6221000000017 BOX'},
      {'id': 'c', 'name': 'COLOGNE', 'barcode': '62250003885 6 7'},
    ]);
    expect(search.search('6221000000017').first, 'a');
    expect(search.search('6221000000999').first, 'a');
    expect(search.search('6225000388567'), ['c']);
  });

  test('multi-file PharmaFly picks import catalog before stock and expiry', () {
    final names = [
      'takrer moshtaraiat.xlsx',
      'takreer enteha2 el sala7eiia.xlsx',
      'tkreer el makhzoon.xlsx',
      'takreer el asnaf.xlsx',
    ]..sort((a, b) => importOrder(a).compareTo(importOrder(b)));
    expect(names.first, 'takreer el asnaf.xlsx');
    expect(names[1], 'tkreer el makhzoon.xlsx');
    expect(names[2], 'takreer enteha2 el sala7eiia.xlsx');
  });

  test('first-run and handover errors become actionable messages', () {
    expect(
      firstRunAccessMessage('42501', 'Active staff membership required'),
      contains('pharmacy_private.members'),
    );
    expect(
      firstRunAccessMessage('PGRST202', 'Could not find the function public.pharmacy_access'),
      contains('all_migrations_combined.sql'),
    );
    expect(firstRunAccessMessage('42501', 'Owner authenticator verification required'), isNull);
    expect(
      counterHandoverMessage(
        const PostgrestException(
          message: 'Handover code is expired or already used',
          code: '23514',
        ),
      ),
      contains('كود التبديل'),
    );
    expect(
      counterHandoverMessage(
        const PostgrestException(
          message: 'Release the other counter before switching apps',
          code: '23514',
        ),
      ),
      contains('أماكن الكاشير'),
    );
  });
}
