import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/ledger.dart';
import 'package:admin_flutter/data/local_database.dart';
import 'package:admin_flutter/data/pharmacy_repository.dart';
import 'package:admin_flutter/data/pharmafly_importer.dart';
import 'package:admin_flutter/data/pharmacy_rules.dart';
import 'package:admin_flutter/views/pharmafly_import_screen.dart';

/// Imports the pharmacy's real PharmaFly exports (if present on this machine)
/// in the same order as the import screen and prints counts + spot checks.
/// Skipped automatically on machines without the files.
const dataDir = r'D:\projects\pharmacy data';
const files = [
  'takreer el asnaf.xlsx',
  'tkreer el makhzoon.xlsx',
  'takreer enteha2 el sala7eiia.xlsx',
  'el mabee3at bta3et mn 2024 le 2026.xlsx',
  'takrer moshtaraiat.xlsx',
];

void main() {
  final present = files.every((f) => File('$dataDir\\$f').existsSync());
  test(
    'real PharmaFly files import with correct stock, expiry and cost',
    () async {
      final now = DateTime(2026, 12, 12, 10);
      final db = LocalDatabase(
        NativeDatabase.memory(),
        Vault(SecretKey(List.filled(32, 3))),
      );
      final repo = PharmacyRepository(
        db,
        actorId: 'owner',
        deviceId: 'counter',
        counter: true,
        owner: true,
        clock: () => now,
      );
      await repo.reload();
      final ordered = [...files]
        ..sort((a, b) => importOrder(a).compareTo(importOrder(b)));
      final only = Platform.environment['PF_FILES'];
      for (final f in ordered) {
        if (only != null && !only.split(',').any(f.contains)) continue;
        final sw = Stopwatch()..start();
        final res = await PharmaflyImporter.importFile(
          fileName: f,
          bytes: File('$dataDir\\$f').readAsBytesSync(),
          repo: repo,
        );
        // ignore: avoid_print
        print(
          'FILE $f type=${res.entityType.name} imported=${res.importedCount} '
          'updated=${res.updatedCount} skipped=${res.skippedCount} '
          'errors=${res.errors.length} secs=${sw.elapsed.inSeconds}'
          '${res.errors.isEmpty ? '' : ' first=${res.errors.first.reason}'}',
        );
      }
      final products = repo.products;
      final withStock = products.where((p) => p.stock > 0).toList();
      final undated = withStock.where((p) => p.undatedUnits > 0).length;
      final expired = withStock.where((p) => p.expiredUnits(now) > 0).length;
      final estimated = withStock.where((p) => p.costSource.isEstimate).length;
      final zeroCost = withStock.where((p) => p.cost <= 0).length;
      // ignore: avoid_print
      print(
        'TOTAL products=${products.length} withStock=${withStock.length} '
        'undated=$undated expired=$expired estimatedCost=$estimated '
        'zeroCost=$zeroCost sales=${repo.documents.where((d) => d['type'] == 'sale').length} '
        'docs=${repo.documents.length}',
      );
      Product? byCode(String c) =>
          products.where((p) => '${p.data['source_id']}' == c).firstOrNull;
      for (final code in ['36587', '32255', '121', '2', '53', '36697', '16011', '35560']) {
        final p = byCode(code);
        if (p == null) {
          // ignore: avoid_print
          print('SPOT $code MISSING');
          continue;
        }
        // ignore: avoid_print
        print(
          'SPOT $code ${p.name} pack=${p.pack} strip=${p.stripUnits} '
          'stock=${p.stock} usable=${p.usable(now)} undated=${p.undatedUnits} '
          'price=${p.priceFor(p.pack) / 100} cost/pack=${(p.cost * p.pack / 100).toStringAsFixed(2)} '
          'src=${p.costSource.name} expiries=${p.batches.map((b) => '${b['expiry_date']}x${b['quantity']}').join(',')}',
        );
      }
      expect(zeroCost, 0, reason: 'every stocked item needs a cost');
      expect(expired, lessThan(withStock.length));
      await db.close();
      repo.dispose();
    },
    skip: present ? false : 'real PharmaFly files not on this machine',
    timeout: const Timeout(Duration(minutes: 90)),
  );
}
