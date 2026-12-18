import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/import_service.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/core/supabase_service.dart';
import 'package:admin_flutter/providers/pos_provider.dart';

void main() {
  late Directory dir;
  late Vault vault;
  late LocalDatabase db;
  late PharmacyRepository repo;
  final now = DateTime(2026, 10, 24, 12);
  Future<void> open() async {
    db = LocalDatabase(NativeDatabase(File('${dir.path}/test.sqlite')), vault);
    repo = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'counter',
      counter: true,
      owner: true,
      clock: () => now,
    );
    await repo.reload();
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pharmacy-test-');
    vault = Vault(SecretKey(List.filled(32, 7)));
    await open();
    await repo.saveProduct({
      'id': 'p1',
      'name': 'Panadol',
      'name_ar': 'بانادول',
      'strength': '500mg',
      'dosage_form': 'tablet',
      'manufacturer': 'GSK',
      'barcode': '0012345',
      'price_minor': 100,
      'pack_units': 20,
      'strip_units': 10,
      'min_stock_alert': 5,
    });
    await repo.saveSupplier({'id': 's1', 'name': 'Supplier'});
  });
  tearDown(() async {
    await db.close();
    repo.dispose();
    await dir.delete(recursive: true);
  });
  Future<void> receive({
    int qty = 20,
    int bonus = 0,
    int discount = 0,
    String expiry = '2027-01-01',
    String ref = 'P1',
  }) => repo.receivePurchase({
    'id': repo.uuid(),
    'party_id': 's1',
    'reference': ref,
    'discount_minor': discount,
    'paid_minor': 0,
    'lines': [
      {
        'product_id': 'p1',
        'quantity': qty,
        'bonus': bonus,
        'unit_price_minor': 50,
        'discount_minor': 0,
        'batch_number': ref,
        'expiry_date': expiry,
      },
    ],
  });
  Future<Json> sale({
    String id = 'sale1',
    int qty = 3,
    int discount = 1,
    int unit = 1,
    int? paid,
  }) => repo.postSale(
    id: id,
    lines: [SaleLine('p1', qty, 100 * unit, unitSize: unit)],
    invoiceDiscount: discount,
    paid: paid ?? qty * 100 * unit - discount,
    method: 'cash',
    customerId: paid == null ? null : 'customer1',
  );
  test('invoice discount allocation preserves every piastre', () {
    expect(allocate(2, [1, 1, 1]), [1, 1, 0]);
    expect(() => allocate(4, [1, 1, 1]), throwsArgumentError);
  });
  test('simple receipt is idempotent with unknown cost', () async {
    final id = repo.uuid();
    Future<void> receiveSimple() => repo.receiveStock(
      id: id,
      productId: 'p1',
      quantity: 2,
      unitSize: 20,
      expiry: '2027-12-31',
    );
    await receiveSimple();
    await receiveSimple();
    final p = await repo.product('p1');
    expect(p.stock, 40);
    expect(p.batches.single['cost_minor'], isNull);
    expect(repo.documents.where((d) => d['type'] == 'purchase'), isEmpty);
    await expectLater(
      repo.receiveStock(
        id: id,
        productId: 'p1',
        quantity: 3,
        unitSize: 20,
        expiry: '2027-12-31',
      ),
      throwsStateError,
    );
    await expectLater(
      repo.receiveStock(
        id: repo.uuid(),
        productId: 'p1',
        quantity: 1,
        unitSize: 1,
        expiry: '2020-01-01',
      ),
      throwsArgumentError,
    );
    expect((await repo.product('p1')).stock, 40);
  });
  test(
    'manual sale keeps stock unchanged and cannot return into stock',
    () async {
      final doc = await repo.postSale(
        id: repo.uuid(),
        lines: [
          const SaleLine.manual(
            'Unlisted item',
            2,
            150,
            reason: 'Not in catalog',
          ),
        ],
        invoiceDiscount: 10,
        paid: 290,
        method: 'cash',
      );
      final line = (doc['lines'] as List).single as Json;
      expect(doc['total_minor'], 290);
      expect(line['allocations'], isEmpty);
      expect(knownLineMargin(line, []), isNull);
      expect((await repo.product('p1')).stock, 0);
      await expectLater(
        repo.postReturn(
          originalId: doc['id'] as String,
          lineIndex: 0,
          quantity: 1,
          saleable: true,
          reason: 'Returned',
        ),
        throwsArgumentError,
      );
      final returned = await repo.postReturn(
        originalId: doc['id'] as String,
        lineIndex: 0,
        quantity: 1,
        saleable: false,
        reason: 'Manual item returned',
      );
      expect(returned['total_minor'], 145);
      expect((await repo.product('p1')).stock, 0);
    },
  );
  test('margin recovers exact batch costs only for saleable returns', () {
    final line = <String, dynamic>{
      'net_minor': 800,
      'allocations': [
        {'quantity': 2, 'cost_minor': 50},
        {'quantity': 2, 'cost_minor': 150},
      ],
    };
    expect(
      knownLineMargin(line, [
        {'quantity': 1, 'total_minor': 200, 'saleable': false},
      ]),
      200,
    );
    expect(
      knownLineMargin(line, [
        {'quantity': 1, 'total_minor': 200, 'saleable': true},
      ]),
      250,
    );
    expect(
      knownLineMargin(line, [
        {
          'quantity': 1,
          'total_minor': 200,
          'saleable': false,
          'prior_quantity': 0,
        },
        {
          'quantity': 2,
          'total_minor': 400,
          'saleable': true,
          'prior_quantity': 1,
        },
      ]),
      0,
    );
    expect(
      knownLineMargin({
        'net_minor': 100,
        'allocations': [
          {'quantity': 1, 'cost_minor': null},
        ],
      }, []),
      isNull,
    );
  });
  test(
    'history links mirrored trial references without reposting stock or balances',
    () async {
      await receive();
      final purchase = repo.documents.single;
      await repo.mirror(purchase['id'] as String, 'LEGACY-1');
      final before = repo.balance('s1', supplier: true);
      final preview = await ImportService.preview(
        'history.csv',
        Uint8List.fromList(
          utf8.encode(
            'reference,party,type,amount\nLEGACY-1,s1,supplier,10\nLEGACY-1,s2,supplier,8',
          ),
        ),
        ImportKind.history,
        {
          'reference': 'reference',
          'party_id': 'party',
          'party_type': 'type',
          'amount': 'amount',
        },
        repo.products,
      );
      expect(preview.ready, true);
      await repo.importReviewed(preview);
      final archive = repo.documents
          .where((d) => d['type'] == 'historical_archive')
          .toList();
      expect(archive.length, 2);
      expect(
        archive.singleWhere((d) => d['party_id'] == 's1')['trial_document_ids'],
        [purchase['id']],
      );
      expect(
        archive.singleWhere(
          (d) => d['party_id'] == 's2',
        )['reconciliation_required'],
        true,
      );
      expect(repo.products.single.stock, 20);
      expect(repo.balance('s1', supplier: true), before);
    },
  );
  test(
    'sale persists across restart and duplicate retry never deducts twice',
    () async {
      await receive();
      await sale();
      expect(repo.products.single.stock, 17);
      await db.close();
      repo.dispose();
      await open();
      await sale();
      expect(repo.products.single.stock, 17);
      expect(repo.documents.where((d) => d['type'] == 'sale').length, 1);
      expect(
        repo.queue
            .where((q) => (q['command'] as Json)['operation'] == 'sale')
            .length,
        1,
      );
      final stored = await File('${dir.path}/test.sqlite').readAsBytes();
      expect(latin1.decode(stored).contains('Panadol'), false);
    },
  );
  test(
    'failed sale is atomic and does not enqueue or reduce inventory',
    () async {
      await receive(qty: 2);
      final count = repo.queue.length;
      await expectLater(sale(qty: 3), throwsStateError);
      expect(repo.products.single.stock, 2);
      expect(repo.queue.length, count);
      expect(repo.documents.where((d) => d['type'] == 'sale'), isEmpty);
    },
  );
  // Policy (Dec 2026): only confirmed-expired stock is blocked. Stock with an
  // unknown expiry is sold and flagged "needs review" instead.
  test('expired batches are never dispensed; unknown-expiry stock is', () async {
    final p = repo.products.single;
    await db.put(
      'product',
      p.changed({
        'batches': [
          {'id': 'expired', 'quantity': 5, 'expiry_date': '2026-10-23'},
          {'id': 'unknown', 'quantity': 5, 'expiry_date': null},
        ],
      }).data,
    );
    await repo.reload();
    final d = await sale(qty: 1);
    final alloc = (d['lines'] as List).first['allocations'] as List;
    expect(alloc.single['batch_id'], 'unknown');
    await expectLater(sale(qty: 5), throwsStateError);
  });
  test('FEFO, strip units and same-day expiry', () async {
    await receive(qty: 10, expiry: '2026-10-24', ref: 'early');
    await receive(qty: 10, expiry: '2027-01-01', ref: 'late');
    final d = await sale(qty: 1, unit: 10, discount: 0);
    expect(
      (d['lines'] as List).first['allocations'][0]['expiry_date'],
      '2026-10-24',
    );
    expect(repo.products.single.stock, 10);
  });
  test(
    'purchase bonus and discounts set total cost over all received units',
    () async {
      await receive(qty: 10, bonus: 2, discount: 100);
      expect(repo.products.single.stock, 12);
      expect(repo.products.single.batches.single['cost_minor'], 400 / 12);
      expect(repo.balance('s1', supplier: true), 400);
    },
  );
  test(
    'partial returns reproduce original discount exactly and reject over-return',
    () async {
      await receive();
      final doc = await sale();
      final refunds = <int>[];
      for (var i = 0; i < 3; i++) {
        final r = await repo.postReturn(
          originalId: doc['id'] as String,
          lineIndex: 0,
          quantity: 1,
          saleable: true,
          reason: 'sealed',
        );
        refunds.add(r['total_minor'] as int);
      }
      expect(refunds.fold(0, (int a, b) => a + b), 299);
      expect(repo.products.single.stock, 20);
      await expectLater(
        repo.postReturn(
          originalId: doc['id'] as String,
          lineIndex: 0,
          quantity: 1,
          saleable: true,
          reason: 'extra',
        ),
        throwsArgumentError,
      );
    },
  );
  test('quarantined return never increases saleable stock', () async {
    await receive();
    final d = await sale();
    await repo.postReturn(
      originalId: d['id'] as String,
      lineIndex: 0,
      quantity: 1,
      saleable: false,
      reason: 'damaged',
    );
    expect(repo.products.single.stock, 17);
  });
  test(
    'supplier return and payment change balance without inventing purchase',
    () async {
      await receive(qty: 10);
      final purchase = repo.documents.single;
      await repo.postReturn(
        originalId: purchase['id'] as String,
        lineIndex: 0,
        quantity: 2,
        saleable: false,
        reason: 'supplier accepted',
      );
      await repo.recordPayment(
        partyId: 's1',
        amount: 100,
        type: 'supplier_payment',
        reason: 'cash payment',
      );
      expect(repo.balance('s1', supplier: true), 300);
      expect(repo.products.single.stock, 8);
    },
  );
  test(
    'partial sale requires a customer and collections reduce credit',
    () async {
      await receive();
      await sale(paid: 100);
      expect(repo.balance('customer1', supplier: false), 199);
      await repo.recordPayment(
        partyId: 'customer1',
        amount: 199,
        type: 'customer_payment',
        reason: 'remaining balance',
      );
      expect(repo.balance('customer1', supplier: false), 0);
    },
  );
  test('remote owner cannot post physical movements', () async {
    final remote = PharmacyRepository(
      db,
      actorId: 'owner',
      deviceId: 'home',
      counter: false,
      owner: true,
    );
    await expectLater(
      remote.postSale(
        id: 'x',
        lines: [const SaleLine('p1', 1, 100)],
        invoiceDiscount: 0,
        paid: 100,
        method: 'cash',
      ),
      throwsStateError,
    );
    remote.dispose();
  });
  test(
    'repeated CSV preserves leading-zero barcode and creates no duplicates',
    () async {
      final bytes = Uint8List.fromList(
        utf8.encode('id,name,barcode,pack,price\r\n2,New item,000001,10,1.50'),
      );
      final mapping = {
        'source_id': 'id',
        'name': 'name',
        'barcode': 'barcode',
        'pack_units': 'pack',
        'price': 'price',
      };
      final preview = await ImportService.preview(
        'export.csv',
        bytes,
        ImportKind.products,
        mapping,
        repo.products,
      );
      expect(preview.ready, true);
      await repo.importReviewed(preview);
      expect(repo.products.last.data['barcode'], '000001');
      await expectLater(repo.importReviewed(preview), throwsStateError);
      expect(repo.products.length, 2);
    },
  );
  test('ambiguous dates and typo matches require owner review', () async {
    final data = Uint8List.fromList(
      utf8.encode('name,pack,price,expiry\nPanado,20,1.00,2027-01-01'),
    );
    final p = await ImportService.preview('a.csv', data, ImportKind.products, {
      'name': 'name',
      'pack_units': 'pack',
      'price': 'price',
      'expiry_date': 'expiry',
    }, repo.products);
    expect(p.rows.single.candidates, ['p1']);
    expect(p.ready, false);
    expect(() => ImportService.date('01/02/2027'), throwsArgumentError);
    expect(() => ImportService.date('2027-02-30'), throwsArgumentError);
  });
  test('XLSX reader keeps text and rejects formula cells', () {
    Uint8List workbook(String cell) {
      final a = Archive();
      final xml = utf8.encode(
        '<worksheet><sheetData><row><c r="A1" t="inlineStr"><is><t>barcode</t></is></c></row><row>$cell</row></sheetData></worksheet>',
      );
      a.addFile(ArchiveFile('xl/worksheets/sheet1.xml', xml.length, xml));
      return Uint8List.fromList(ZipEncoder().encode(a));
    }

    expect(
      ImportService.read(
        'a.xlsx',
        workbook('<c r="A2" t="inlineStr"><is><t>000123</t></is></c>'),
      )[1][0],
      '000123',
    );
    expect(
      () => ImportService.read(
        'a.xlsx',
        workbook('<c r="A2"><f>1+1</f><v>2</v></c>'),
      ),
      throwsArgumentError,
    );
  });
  test('stock snapshot cannot overwrite trial sales', () async {
    await receive();
    await sale();
    final bytes = Uint8List.fromList(
      utf8.encode('id,name,pack,price,stock\nnew,Other,1,2,20'),
    );
    final p = await ImportService.preview(
      'stock.csv',
      bytes,
      ImportKind.stockSnapshot,
      {
        'source_id': 'id',
        'name': 'name',
        'pack_units': 'pack',
        'price': 'price',
        'quantity': 'stock',
      },
      repo.products,
    );
    await expectLater(repo.importReviewed(p), throwsStateError);
    expect(repo.products.single.stock, 17);
  });
  test(
    'encrypted backup restores records and pending commands; wrong password fails',
    () async {
      await receive();
      await sale();
      final bytes = await repo.backup('long secure backup password');
      final recovered = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 9))),
      );
      final r = PharmacyRepository(
        recovered,
        actorId: 'owner',
        deviceId: 'counter',
        counter: true,
        owner: true,
      );
      await expectLater(
        r.restore(bytes, 'incorrect password'),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      await r.restore(bytes, 'long secure backup password');
      expect(r.products.single.stock, 17);
      expect(r.queue.length, repo.queue.length);
      await recovered.close();
      r.dispose();
    },
  );
  test('shortages use explicit fallback then demand and incoming packs', () {
    final p = Product({
      'id': 'p',
      'name': 'P',
      'pack_units': 10,
      'min_stock_alert': 5,
      'target_units': 20,
      'batches': [],
    });
    expect(
      Shortage.calculate(
        product: p,
        sold: 0,
        historyDays: 0,
        incoming: 0,
        now: now,
      ).quantity,
      20,
    );
    expect(
      Shortage.calculate(
        product: p,
        sold: 28,
        historyDays: 28,
        incoming: 3,
        now: now,
      ).quantity,
      10,
    );
  });
  test(
    'multiple purchase batches of the same product commit one revision',
    () async {
      await repo.receivePurchase({
        'id': repo.uuid(),
        'party_id': 's1',
        'reference': 'MULTI',
        'discount_minor': 1,
        'paid_minor': 0,
        'lines': [
          for (final expiry in ['2027-01-01', '2028-01-01'])
            {
              'product_id': 'p1',
              'quantity': 5,
              'bonus': 0,
              'unit_price_minor': 50,
              'discount_minor': 0,
              'batch_number': expiry,
              'expiry_date': expiry,
            },
        ],
      });
      expect(repo.products.single.stock, 10);
      expect(repo.products.single.batches.length, 2);
      expect(repo.products.single.version, 2);
    },
  );
  test(
    'a cloud snapshot never overwrites unsynchronized local changes',
    () async {
      await receive();
      await sale();
      final p = repo.products.single;
      await repo.mergeSnapshot([
        {
          'kind': 'product',
          'body': {...p.data, 'batches': [], 'version': 99},
        },
      ], now.toUtc().toIso8601String());
      expect(repo.products.single.stock, 17);
      for (final row in await db.queue()) {
        await db.state(row['id'] as String, 'synced');
      }
      await repo.mergeSnapshot([
        {
          'kind': 'product',
          'body': {...p.data, 'price_minor': 200, 'version': 99},
        },
      ], now.toUtc().toIso8601String());
      expect(repo.products.single.price, 200);
      expect(repo.products.single.stock, 17);
    },
  );
  test('retrying an existing sale with changed content fails safely', () async {
    await receive();
    await sale();
    await expectLater(sale(qty: 2), throwsStateError);
    expect(repo.products.single.stock, 17);
  });
  test(
    'supplier directory and opening balances preserve legacy references',
    () async {
      final directory = Uint8List.fromList(
        utf8.encode('id,name,phone\nlegacy1,Legacy Supplier,00123'),
      );
      await repo.importReviewed(
        await ImportService.preview(
          'suppliers.csv',
          directory,
          ImportKind.suppliers,
          {'source_id': 'id', 'name': 'name', 'phone': 'phone'},
          repo.products,
        ),
      );
      final balances = Uint8List.fromList(
        utf8.encode(
          'reference,party,type,amount\nOPEN1,legacy1,supplier,15.25',
        ),
      );
      await repo.importReviewed(
        await ImportService.preview(
          'balances.csv',
          balances,
          ImportKind.openingBalances,
          {
            'reference': 'reference',
            'party_id': 'party',
            'party_type': 'type',
            'amount': 'amount',
          },
          repo.products,
        ),
      );
      final imported = repo.suppliers.singleWhere(
        (s) => s['source_id'] == 'legacy1',
      );
      expect(imported['phone'], '00123');
      expect(repo.balance(imported['id'] as String, supplier: true), 1525);
    },
  );
  test(
    'opening snapshot groups distinct batches and unknown expiry needs verification',
    () async {
      final bytes = Uint8List.fromList(
        utf8.encode(
          'id,name,pack,price,qty,batch,expiry\nnew,Other,1,2,3,B1,2027-01-01\nnew,Other,1,2,4,B2,',
        ),
      );
      final p = await ImportService.preview(
        'opening.csv',
        bytes,
        ImportKind.stockSnapshot,
        {
          'source_id': 'id',
          'name': 'name',
          'pack_units': 'pack',
          'price': 'price',
          'quantity': 'qty',
          'batch_number': 'batch',
          'expiry_date': 'expiry',
        },
        repo.products,
      );
      await repo.importReviewed(p);
      final imported = repo.products.singleWhere((p) => p.name == 'Other');
      expect(imported.stock, 7);
      // Undated stock stays sellable; it is only flagged for review.
      expect(imported.usable(now), 7);
      expect(imported.undatedUnits, 4);
      await repo.verifyBatch(
        imported.id,
        imported.batches.last['id'] as String,
        '2028-01-01',
        null,
        'Physically checked package',
      );
      final verified = repo.products.singleWhere((p) => p.id == imported.id);
      expect(verified.usable(now), 7);
      expect(verified.undatedUnits, 0);
    },
  );
  test(
    'pack purchasing and mixed-unit sales preserve exact pack prices',
    () async {
      await repo.saveProduct({
        ...repo.products.single.data,
        'pack_price_minor': 1999,
      });
      await repo.receivePurchase({
        'id': repo.uuid(),
        'party_id': 's1',
        'reference': 'PACKS',
        'discount_minor': 0,
        'paid_minor': 0,
        'lines': [
          {
            'product_id': 'p1',
            'quantity': 2,
            'unit_size': 20,
            'bonus': 0,
            'unit_price_minor': 5250,
            'discount_minor': 0,
            'batch_number': 'P',
            'expiry_date': '2027-01-01',
          },
        ],
      });
      expect(repo.products.single.stock, 40);
      expect(repo.products.single.batches.single['cost_minor'], 262.5);
      await repo.postSale(
        id: 'mixed',
        lines: [
          const SaleLine('p1', 1, 1999, unitSize: 20),
          const SaleLine('p1', 3, 100),
        ],
        invoiceDiscount: 0,
        paid: 2299,
        method: 'cash',
      );
      expect(repo.products.single.stock, 17);
      expect(repo.products.single.version, 4);
      expect(() => piastres(0.025), throwsArgumentError);
    },
  );
  test(
    'barcode selection defaults to a full pack, not a single tablet',
    () async {
      SupabaseService.instance.repository = repo;
      final medicine = (await SupabaseService.instance.fetchMedicines()).single;
      final pos = PosProvider();
      pos.addToCart(medicine);
      expect(pos.cart.single.unitSize, 20);
      expect(pos.subtotal, 20);
      pos.setUnit(0, 1);
      pos.addToCart(medicine);
      expect(pos.cart.length, 2);
      expect(pos.cart.last.unitSize, 20);
      pos.dispose();
      SupabaseService.instance.repository = null;
    },
  );
  test(
    'allocated payments and refunds cannot exceed their documents',
    () async {
      await receive();
      final d = await sale(paid: 0);
      await expectLater(
        repo.recordPayment(
          partyId: 'customer1',
          amount: 300,
          type: 'customer_payment',
          reason: 'too much',
          originalId: d['id'] as String,
        ),
        throwsArgumentError,
      );
      await repo.recordPayment(
        partyId: 'customer1',
        amount: 299,
        type: 'customer_payment',
        reason: 'full payment',
        originalId: d['id'] as String,
      );
      final r = await repo.postReturn(
        originalId: d['id'] as String,
        lineIndex: 0,
        quantity: 1,
        saleable: true,
        reason: 'return',
      );
      await repo.recordPayment(
        partyId: 'customer1',
        amount: r['total_minor'] as int,
        type: 'customer_refund',
        reason: 'cash refund',
        originalId: r['id'] as String,
      );
      await expectLater(
        repo.recordPayment(
          partyId: 'customer1',
          amount: 1,
          type: 'customer_refund',
          reason: 'duplicate refund',
          originalId: r['id'] as String,
        ),
        throwsArgumentError,
      );
    },
  );
  test(
    'deferred import review retains the encrypted source and resumes matching',
    () async {
      final bytes = Uint8List.fromList(
        utf8.encode(
          'name,pack,price,strength,form,maker\nPanado,20,1,500mg,tablet,GSK',
        ),
      );
      final p = await ImportService.preview(
        'review.csv',
        bytes,
        ImportKind.products,
        {
          'name': 'name',
          'pack_units': 'pack',
          'price': 'price',
          'strength': 'strength',
          'dosage_form': 'form',
          'manufacturer': 'maker',
        },
        repo.products,
      );
      p.rows.single.decision = 'defer';
      expect(p.ready, false);
      await repo.saveImportReview(p);
      expect(repo.importReviews.single['bytes'], base64Encode(bytes));
      p.rows.single.decision = 'p1';
      await repo.importReviewed(p);
      expect(repo.products.single.data['aliases'], contains('Panado'));
      expect(repo.importReviews, isEmpty);
    },
  );
  test(
    'incremental sync cursor and counter freshness persist across restart',
    () async {
      await repo.mergeSnapshot(
        [],
        now.toUtc().toIso8601String(),
        cursor: '782',
        access: {
          'counter_last_seen': now.toUtc().toIso8601String(),
          'counter_pending': 3,
        },
      );
      await db.close();
      repo.dispose();
      await open();
      expect((await db.get('sync-meta'))!['cursor'], '782');
      expect(repo.counterLastSeen, now.toUtc());
      expect(repo.counterPending, 3);
    },
  );
}
