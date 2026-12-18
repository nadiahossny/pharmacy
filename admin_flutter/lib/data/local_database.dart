import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'ledger.dart';
import '../core/app_identity.dart';

class Vault {
  final SecretKey key;
  final _cipher = AesGcm.with256bits();
  Vault(this.key);
  List<int>? _raw;
  Future<List<int>> rawKey() async => _raw ??= await key.extractBytes();
  static Future<Vault> open(String namespace) async {
    const storage = FlutterSecureStorage();
    final keyName = 'pharmacy-vault-$namespace';
    var encoded = await storage.read(key: keyName);
    if (encoded == null) {
      encoded = base64Encode(
        await (await AesGcm.with256bits().newSecretKey()).extractBytes(),
      );
      await storage.write(key: keyName, value: encoded);
    }
    return Vault(SecretKey(base64Decode(encoded)));
  }

  Future<String> seal(Object value) async {
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(value)),
      secretKey: key,
    );
    return base64Encode(box.concatenation());
  }

  Future<dynamic> unseal(String text) async => jsonDecode(
    utf8.decode(
      await _cipher.decrypt(
        SecretBox.fromConcatenation(
          base64Decode(text),
          nonceLength: 12,
          macLength: 16,
        ),
        secretKey: key,
      ),
    ),
  );
}

/// Decrypts sealed bodies to their JSON text. Runs inside a worker isolate.
Future<List<String>> _decryptBatch(List<int> raw, List<String> bodies) async {
  final cipher = AesGcm.with256bits();
  final key = SecretKey(raw);
  final out = <String>[];
  for (final body in bodies) {
    out.add(
      utf8.decode(
        await cipher.decrypt(
          SecretBox.fromConcatenation(
            base64Decode(body),
            nonceLength: 12,
            macLength: 16,
          ),
          secretKey: key,
        ),
      ),
    );
  }
  return out;
}

Future<List<String>> _spawnDecrypt(List<int> raw, List<String> bodies) =>
    Isolate.run(() => _decryptBatch(raw, bodies));

/// Encrypted payload store. Only opaque IDs, record kinds and sync state are indexed.
/// Financial amounts, names, barcodes, session data and attachments are encrypted.
class LocalDatabase extends GeneratedDatabase {
  final Vault vault;
  LocalDatabase(super.executor, this.vault);
  static Future<LocalDatabase> open(String namespace) async {
    final dir = await getApplicationSupportDirectory();
    namespace = AppIdentity.id == 'pharmacy'
        ? namespace
        : '${AppIdentity.id}-$namespace';
    return LocalDatabase(
      NativeDatabase.createInBackground(
        File('${dir.path}/pharmacy-$namespace.sqlite'),
      ),
      await Vault.open(namespace),
    );
  }

  static Future<void> checkCounterCaches(
    String pharmacyId,
    String userId,
  ) async {
    final directory = await getApplicationSupportDirectory();
    pharmacyId = AppIdentity.id == 'pharmacy'
        ? pharmacyId
        : '${AppIdentity.id}-$pharmacyId';
    final current = 'pharmacy-$pharmacyId-$userId.sqlite';
    await for (final entry in directory.list()) {
      final name = entry.uri.pathSegments.last;
      if (entry is! File ||
          !name.startsWith('pharmacy-$pharmacyId-') ||
          !name.endsWith('.sqlite') ||
          name == current) {
        continue;
      }
      final probe = LocalDatabase(
        NativeDatabase(entry),
        Vault(SecretKey(List.filled(32, 0))),
      );
      try {
        final count = await probe
            .customSelect(
              "SELECT COUNT(*) AS n FROM outbox WHERE state <> 'synced'",
            )
            .getSingle();
        if (count.read<int>('n') > 0) {
          throw StateError(
            'Another counter account has unsynchronized work. Sign in as that person and synchronize before switching accounts.',
          );
        }
      } finally {
        await probe.close();
      }
    }
  }

  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement(
        'CREATE TABLE records (id TEXT PRIMARY KEY, kind TEXT NOT NULL, body TEXT NOT NULL)',
      );
      await customStatement('CREATE INDEX records_kind ON records(kind)');
      await customStatement(
        'CREATE TABLE outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL, state TEXT NOT NULL, body TEXT NOT NULL, error TEXT)',
      );
    },
  );
  // Decrypting with pure-Dart AES-GCM is the slow part of every read: with
  // ~22k catalog items a full reload took seconds. Plaintext is cached by
  // ciphertext, so a cached entry can never be stale (a changed record has a
  // new ciphertext and simply misses). [_cipherOf] keeps one entry per row.
  final _plain = <String, String>{};
  final _cipherOf = <String, String>{};

  /// Record ids written since the repository last asked, by kind. A rolled
  /// back transaction sets [_changesUnknown] so the next reload reads all.
  final _changed = <String, Set<String>>{};
  var _changesUnknown = true;
  List<Json>? _queueCache;

  Future<String> _open(String key, String body) async {
    final hit = _plain[body];
    if (hit != null) return hit;
    final text = jsonEncode(await vault.unseal(body));
    final previous = _cipherOf[key];
    if (previous != null) _plain.remove(previous);
    _cipherOf[key] = body;
    _plain[body] = text;
    return text;
  }

  /// Like [_open] for many rows at once. Cache misses (every row right after
  /// sign-in, when the cache is empty) are decrypted on background isolates
  /// in parallel, so opening a 70k-record pharmacy no longer freezes the UI.
  Future<List<String>> _openMany(List<String> keys, List<String> bodies) async {
    final out = List<String?>.filled(bodies.length, null);
    final misses = <int>[];
    for (var i = 0; i < bodies.length; i++) {
      final hit = _plain[bodies[i]];
      if (hit != null) {
        out[i] = hit;
      } else {
        misses.add(i);
      }
    }
    if (misses.length < 64) {
      for (final i in misses) {
        out[i] = await _open(keys[i], bodies[i]);
      }
    } else {
      final raw = await vault.rawKey();
      final workers = math.max(
        1,
        math.min(4, Platform.numberOfProcessors - 1),
      );
      final size = (misses.length / workers).ceil();
      final parts = <List<int>>[
        for (var s = 0; s < misses.length; s += size)
          misses.sublist(s, math.min(s + size, misses.length)),
      ];
      final results = await Future.wait([
        for (final part in parts)
          _spawnDecrypt(raw, [for (final i in part) bodies[i]]),
      ]);
      for (var p = 0; p < parts.length; p++) {
        for (var j = 0; j < parts[p].length; j++) {
          final i = parts[p][j];
          final text = results[p][j];
          final previous = _cipherOf[keys[i]];
          if (previous != null) _plain.remove(previous);
          _cipherOf[keys[i]] = bodies[i];
          _plain[bodies[i]] = text;
          out[i] = text;
        }
      }
    }
    return out.cast<String>();
  }

  Json _decode(String text) =>
      Map<String, dynamic>.from(jsonDecode(text) as Map);

  void _mark(String kind, String id) =>
      _changed.putIfAbsent(kind, () => <String>{}).add(id);

  /// The ids changed since the last call, by kind, or null when they are not
  /// known (first load, or after a rollback) and everything must be re-read.
  Map<String, Set<String>>? takeChanges() {
    final result = _changesUnknown ? null : Map.of(_changed);
    _changed.clear();
    _changesUnknown = false;
    return result;
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) async {
    try {
      return await super.transaction(action, requireNew: requireNew);
    } catch (_) {
      // Anything read or cached inside the failed transaction is suspect.
      _queueCache = null;
      _changesUnknown = true;
      rethrow;
    }
  }

  Future<Json?> get(String id) async {
    final row = await customSelect(
      'SELECT body FROM records WHERE id = ?',
      variables: [Variable(id)],
    ).getSingleOrNull();
    return row == null
        ? null
        : _decode(await _open(id, row.read<String>('body')));
  }

  /// The record and its kind, for incremental reloads.
  Future<({String kind, Json record})?> getWithKind(String id) async {
    final row = await customSelect(
      'SELECT kind, body FROM records WHERE id = ?',
      variables: [Variable(id)],
    ).getSingleOrNull();
    if (row == null) return null;
    return (
      kind: row.read<String>('kind'),
      record: _decode(await _open(id, row.read<String>('body'))),
    );
  }

  Future<List<Json>> list(String kind) async {
    final rows = await customSelect(
      'SELECT id, body FROM records WHERE kind = ? ORDER BY rowid',
      variables: [Variable(kind)],
    ).get();
    final texts = await _openMany(
      [for (final r in rows) r.read<String>('id')],
      [for (final r in rows) r.read<String>('body')],
    );
    return [for (final t in texts) _decode(t)];
  }

  Future<void> put(String kind, Json record) async {
    final id = record['id'] as String;
    final text = jsonEncode(record);
    final body = await vault.seal(record);
    await customStatement(
      'INSERT INTO records(id,kind,body) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,body=excluded.body',
      [id, kind, body],
    );
    _mark(kind, id);
    final previous = _cipherOf[id];
    if (previous != null) _plain.remove(previous);
    _cipherOf[id] = body;
    _plain[body] = text;
  }

  Future<void> remove(String kind, String id) async {
    await customStatement('DELETE FROM records WHERE id=?', [id]);
    _mark(kind, id);
    final previous = _cipherOf.remove(id);
    if (previous != null) _plain.remove(previous);
  }

  Future<void> enqueue(Json command) async {
    final cached = _queueCache;
    _queueCache = null;
    await customStatement('INSERT INTO outbox(id,state,body) VALUES(?,?,?)', [
      command['id'],
      'pending',
      await vault.seal(command),
    ]);
    // Append instead of re-reading: after a big import the outbox holds
    // ~200 large commands, and re-decoding all of them on every sale and
    // every sync was a visible stall.
    if (cached != null) {
      _queueCache = cached
        ..add({
          'id': command['id'],
          'state': 'pending',
          'error': null,
          'command': _decode(jsonEncode(command)),
        });
    }
  }

  /// The outbox in order. Commands never change once queued, so the decoded
  /// list is kept until a command is added or its state changes.
  Future<List<Json>> queue() async {
    final cached = _queueCache;
    if (cached != null) return List.of(cached);
    final rows = await customSelect('SELECT * FROM outbox ORDER BY seq').get();
    final texts = await _openMany(
      [for (final r in rows) 'outbox:${r.read<String>('id')}'],
      [for (final r in rows) r.read<String>('body')],
    );
    final out = <Json>[
      for (var i = 0; i < rows.length; i++)
        {
          'id': rows[i].read<String>('id'),
          'state': rows[i].read<String>('state'),
          'error': rows[i].readNullable<String>('error'),
          'command': _decode(texts[i]),
        },
    ];
    _queueCache = out;
    return List.of(out);
  }

  Future<void> state(String id, String state, [String? error]) async {
    await customStatement('UPDATE outbox SET state=?, error=? WHERE id=?', [
      state,
      error,
      id,
    ]);
    final cached = _queueCache;
    final at = cached?.indexWhere((r) => r['id'] == id) ?? -1;
    if (at >= 0) {
      cached![at] = {...cached[at], 'state': state, 'error': error};
    } else {
      _queueCache = null;
    }
  }

  Future<void> removeOutbox(String id) async {
    await customStatement('DELETE FROM outbox WHERE id=?', [id]);
    final cipher = _cipherOf.remove('outbox:$id');
    if (cipher != null) _plain.remove(cipher);
    final cached = _queueCache;
    if (cached != null) {
      _queueCache = cached.where((r) => r['id'] != id).toList();
    }
  }

  /// Removes synced bulk-import chunks and old synced outbox rows so
  /// re-opening the app on slower devices never re-reads hundreds of old
  /// import commands. Pending and conflicted ('attention') rows stay intact.
  Future<int> pruneSyncedOutbox({
    DateTime? now,
    Duration maxAge = const Duration(days: 2),
    int keepRecent = 20,
  }) async {
    final rows = await queue();
    final synced = <Json>[
      for (final r in rows)
        if (r['state'] == 'synced') r,
    ];
    if (synced.isEmpty) return 0;
    final cutoff = (now ?? DateTime.now()).toUtc().subtract(maxAge);
    final toDelete = <String>{};
    final remainingSynced = <String>[];
    for (final r in synced) {
      final id = r['id'] as String;
      final cmd = r['command'] as Json?;
      final op = cmd?['operation'] as String?;
      final at = DateTime.tryParse('${cmd?['at'] ?? ''}')?.toUtc();
      if (op == 'pharmafly_import' || (at != null && at.isBefore(cutoff))) {
        toDelete.add(id);
      } else {
        remainingSynced.add(id);
      }
    }
    if (remainingSynced.length > keepRecent) {
      toDelete.addAll(
        remainingSynced.take(remainingSynced.length - keepRecent),
      );
    }
    if (toDelete.isEmpty) return 0;
    await transaction(() async {
      final ids = toDelete.toList();
      for (var i = 0; i < ids.length; i += 200) {
        final chunk = ids.sublist(i, math.min(i + 200, ids.length));
        final placeholders = List.filled(chunk.length, '?').join(',');
        await customStatement(
          "DELETE FROM outbox WHERE state = 'synced' AND id IN ($placeholders)",
          chunk,
        );
      }
    });
    for (final id in toDelete) {
      final cipher = _cipherOf.remove('outbox:$id');
      if (cipher != null) _plain.remove(cipher);
    }
    final cached = _queueCache;
    if (cached != null) {
      _queueCache = cached
          .where((r) => !toDelete.contains(r['id']))
          .toList();
    }
    return toDelete.length;
  }

  Future<Json> snapshot() async => transaction(() async {
    final rows = await customSelect('SELECT * FROM records').get();
    return {
      'format': 1,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'records': [
        for (final r in rows)
          {
            'kind': r.read<String>('kind'),
            'record': _decode(
              await _open(r.read<String>('id'), r.read<String>('body')),
            ),
          },
      ],
      'outbox': await queue(),
    };
  });
}
