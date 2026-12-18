import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Per-installation identity; both apps use the same cloud ledger and account.
abstract final class AppIdentity {
  static String id = 'pharmacy';
  static String title = 'PharmaSys';
  static String receiptFont = 'assets/fonts/Cairo.ttf';
  static String storageKey(String key) => id == 'pharmacy' ? key : '$key-$id';
}

abstract class KeyValueStore {
  Future<String?> read({required String key});
  Future<void> write({required String key, required String value});
  Future<void> delete({required String key});
}

class ScopedSecureStorage implements KeyValueStore {
  const ScopedSecureStorage();
  static const _secure = FlutterSecureStorage();
  @override
  Future<String?> read({required String key}) =>
      _secure.read(key: AppIdentity.storageKey(key));
  @override
  Future<void> write({required String key, required String value}) =>
      _secure.write(key: AppIdentity.storageKey(key), value: value);
  @override
  Future<void> delete({required String key}) =>
      _secure.delete(key: AppIdentity.storageKey(key));
}
