import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/local_database.dart';

void main() {
  test('re-opened database decrypts many rows on background isolates', () async {
    final dir = await Directory.systemTemp.createTemp('bulk');
    final file = File('${dir.path}/p.sqlite');
    final key = SecretKey(List.filled(32, 7));
    final a = LocalDatabase(NativeDatabase(file), Vault(key));
    await a.transaction(() async {
      for (var i = 0; i < 300; i++) {
        await a.put('product', {'id': 'p$i', 'name': 'دواء $i', 'n': i});
      }
      await a.enqueue({'id': 'c1', 'changes': []});
    });
    await a.close();
    // A fresh instance has an empty cache, like a new sign-in.
    final b = LocalDatabase(NativeDatabase(file), Vault(key));
    final list = await b.list('product');
    expect(list.length, 300);
    expect(list[299]['name'], 'دواء 299');
    expect(list.map((p) => p['n']), List.generate(300, (i) => i));
    final q = await b.queue();
    expect(q.single['state'], 'pending');
    await b.state('c1', 'synced');
    expect((await b.queue()).single['state'], 'synced');
    await b.enqueue({'id': 'c2', 'changes': []});
    expect((await b.queue()).map((r) => r['id']), ['c1', 'c2']);
    await b.close();
    await dir.delete(recursive: true);
  });
}
