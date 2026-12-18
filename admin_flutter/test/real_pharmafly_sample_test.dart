// Runs only when PHARMAFLY_SAMPLE_DIR points at trimmed real PharmaFly
// exports (first ~80 rows of each). The files stay off GitHub.
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_importer.dart';
import 'package:admin_flutter/data/shortage_report.dart';
import 'package:admin_flutter/data/derived_reports.dart';
import 'package:admin_flutter/views/pharmafly_import_screen.dart';

void main() {
  final dirPath = Platform.environment['PHARMAFLY_SAMPLE_DIR'];
  final skip = dirPath == null ? 'set PHARMAFLY_SAMPLE_DIR' : null;
  final now = DateTime(2026, 12, 13, 10);

  Future<(LocalDatabase, PharmacyRepository)> openRepo() async {
    final db = LocalDatabase(
      NativeDatabase.memory(),
      Vault(SecretKey(List.filled(32, 5))),
    );
    final repo = PharmacyRepository(db,
        actorId: 'owner', deviceId: 'dev-1', counter: true, owner: true,
        clock: () => now);
    await repo.reload();
    return (db, repo);
  }

  Future<List<PharmaflyImportResult>> importAll(PharmacyRepository repo) async {
    final files = Directory(dirPath!)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.xlsx'))
        .toList()
      ..sort((a, b) => importOrder(a.uri.pathSegments.last)
          .compareTo(importOrder(b.uri.pathSegments.last)));
    final out = <PharmaflyImportResult>[];
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        out.add(await PharmaflyImporter.importFile(
            fileName: name, bytes: await f.readAsBytes(), repo: repo));
      } catch (e) {
        // Shortage / slow-mover reports are routed elsewhere on purpose.
        if ('$e'.contains('فاتخطيناه') || '$e'.contains('اتخط')) {
          // ignore: avoid_print
          print('$name: routed elsewhere ($e)');
          continue;
        }
        fail('$name failed to import: $e');
      }
    }
    return out;
  }

  test('real PharmaFly samples: import, re-import, sell, return, reports',
      skip: skip, () async {
    final (db, repo) = await openRepo();
    addTearDown(() async {
      await db.close();
      repo.dispose();
    });

    final first = await importAll(repo);
    for (final r in first) {
      // ignore: avoid_print
      print('${r.fileName}: ${r.entityType.name} rows=${r.totalRows} '
          'new=${r.importedCount} upd=${r.updatedCount} skip=${r.skippedCount} '
          'errors=${r.errors.length}'
          '${r.errors.isEmpty ? '' : ' e.g. row ${r.errors.first.rowNumber}: ${r.errors.first.reason}'}');
    }
    final products = repo.products.length;
    expect(products, greaterThan(0));
    expect(repo.products.every((p) => p.stock >= 0), isTrue,
        reason: 'no negative stock after import');
    expect(repo.products.every((p) => (p.data['name'] ?? '').toString().trim().isNotEmpty), isTrue);

    // Re-import the same files: nothing new, no duplicates.
    final second = await importAll(repo);
    expect(second.fold<int>(0, (n, r) => n + r.importedCount), 0,
        reason: 're-import must not create new records');
    expect(repo.products.length, products);

    // Sell one unit of an imported, sellable product, then return it.
    final sellable = repo.products.where((p) => p.usable(now) > 0).toList();
    // ignore: avoid_print
    print('products=$products sellable=${sellable.length}');
    if (sellable.isNotEmpty) {
      final p = sellable.first;
      final before = p.stock;
      final sale = await repo.postSale(
        id: repo.uuid(),
        lines: [SaleLine(p.id, 1, 1000)],
        invoiceDiscount: 0, paid: 1000, method: 'cash');
      expect(repo.productIndex[p.id]!.stock, before - 1);
      await repo.postReturn(originalId: sale['id'] as String, lineIndex: 0,
          quantity: 1, saleable: true, reason: 'تجربة');
      expect(repo.productIndex[p.id]!.stock, before);
    }

    // Reports build on imported data without throwing.
    ShortageReport.build(products: repo.products, documents: repo.documents, now: now);
    DerivedReports.expiryGrouped(repo, isOwner: true, now: now);
    DerivedReports.shortages(repo, isOwner: true, now: now);
    expect((await db.queue()).isNotEmpty, isTrue,
        reason: 'imported data is queued for cloud sync');
  });
}
