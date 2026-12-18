import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../data/pharmacy_repository.dart';

/// Runs while the owner app is open; a separate scheduled maintenance tool
/// handles unattended cloud backups. No plaintext backups are written.
class DailyBackupService {
  static const _storage = FlutterSecureStorage();
  static String _key(PharmacyRepository repo) =>
      'backup-config-${repo.actorId}-${repo.deviceId}';
  static Future<void> configure(
    PharmacyRepository repo,
    String directory,
    String password,
  ) async {
    repo.check(administrative: true);
    if (password.length < 12) {
      throw ArgumentError(
        'Use at least 12 characters and keep an off-device recovery copy.',
      );
    }
    await _storage.write(
      key: _key(repo),
      value: jsonEncode({'directory': directory, 'password': password}),
    );
    await run(repo, force: true);
  }

  static Future<void> run(PharmacyRepository repo, {bool force = false}) async {
    if (!repo.owner || !repo.counter || repo.busy) return;
    final encoded = await _storage.read(key: _key(repo));
    if (encoded == null) return;
    final config = jsonDecode(encoded) as Map;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final meta = await repo.db.get('backup-meta');
    if (!force && meta?['day'] == today) return;
    final directory = Directory(config['directory'] as String);
    if (!await directory.exists()) {
      throw StateError(
        'Backup destination unavailable. Connect the backup drive.',
      );
    }
    final bytes = await repo.backup(config['password'] as String);
    final target = File('${directory.path}/pharmacy-$today.pharmacy');
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(target.path);
    await repo.db.put('meta', {
      'id': 'backup-meta',
      'at': DateTime.now().toUtc().toIso8601String(),
      'day': today,
      'destination': directory.path,
    });
  }
}
