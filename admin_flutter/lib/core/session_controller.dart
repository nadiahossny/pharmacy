import 'dart:async';
import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../data/ledger.dart';
import '../data/local_database.dart';
import '../data/pharmacy_repository.dart';
import '../data/sandbox_seed.dart';
import '../services/daily_backup_service.dart';
import 'app_identity.dart';
import 'supabase_service.dart';

class SessionController extends ChangeNotifier {
  static const storage = ScopedSecureStorage();
  static const Duration offlineWindow = Duration(hours: 24);
  static const Duration clockSkewTolerance = Duration(minutes: 5);
  static const int maxPinFailures = 5;

  /// 4-digit quick PIN (up to 12 digits allowed). Protected by PBKDF2
  /// (210k rounds), a 5-attempt wipe, and the 24-hour offline window.
  static final RegExp pinPattern = RegExp(r'^\d{4,12}$');
  static const profilesKey = 'pharmacy-profiles';

  final KeyValueStore _store;
  final DateTime Function() _clock;
  final Future<LocalDatabase> Function(String namespace) _openDatabase;
  final Future<void> Function(String pharmacyId, String userId)
  _checkCounterCaches;
  final Future<dynamic> Function(String fn, Map<String, dynamic> params)?
  _rpcOverride;

  SessionController({
    KeyValueStore? store,
    DateTime Function()? clock,
    Future<LocalDatabase> Function(String namespace)? openDatabase,
    Future<void> Function(String pharmacyId, String userId)? checkCounterCaches,
    Future<dynamic> Function(String fn, Map<String, dynamic> params)? rpc,
  }) : _store = store ?? storage,
       _clock = clock ?? DateTime.now,
       _openDatabase = openDatabase ?? LocalDatabase.open,
       _checkCounterCaches =
           checkCounterCaches ?? LocalDatabase.checkCounterCaches,
       _rpcOverride = rpc;

  PharmacyRepository? repository;
  LocalDatabase? _warmDb;
  String? _warmDbNamespace;
  Timer? _timer, _expiryTimer;
  Json? _access;
  bool online = false,
      syncing = false,
      demo = false,
      mfaRequired = false,
      _disposed = false;
  String? backupMessage;
  String? message, enrollmentSecret, enrollmentUri, factorId;

  /// The reason the last sync failed, when it was not simply "no internet".
  /// Null while syncing, offline, in demo, or after a successful sync.
  String? get syncIssue =>
      !demo && online && message != null && message!.isNotEmpty
      ? message
      : null;
  String deviceId = '';
  String deviceProof = '';
  String? handoverCode;
  bool switchingCounter = false;
  DateTime? _until, _lastSeenUtc;
  Duration? _remainingAtStart;
  final Stopwatch _sessionWatch = Stopwatch();

  DateTime? get authorizedUntil => _until;

  Future<dynamic> _rpc(String fn, {Map<String, dynamic>? params}) {
    if (_rpcOverride != null) {
      return _rpcOverride(fn, params ?? const {});
    }
    final client = SupabaseService.instance.client;
    if (client == null) {
      throw StateError('احفظ رابط المشروع والمفتاح العام الأول.');
    }
    return client.rpc(fn, params: params);
  }

  Future<void> _recordClockHighWatermark(DateTime nowUtc) async {
    final existingRaw = await _store.read(key: 'pharmacy-clock-hwm');
    final existing = DateTime.tryParse(existingRaw ?? '')?.toUtc();
    final next = existing != null && existing.isAfter(nowUtc)
        ? existing
        : nowUtc;
    await _store.write(
      key: 'pharmacy-clock-hwm',
      value: next.toIso8601String(),
    );
  }

  String get role =>
      (_access?['role'] as String?) ??
      (repository?.owner == true ? 'owner' : 'staff');
  bool get isOwner => repository?.owner ?? (role == 'owner');
  String get userEmail => _access?['email'] as String? ?? '';
  String get displayName {
    final name = _access?['display_name'] as String? ?? '';
    return name.isNotEmpty ? name : userEmail;
  }

  Future<String> device() async {
    deviceId = await _store.read(key: 'pharmacy-device') ?? const Uuid().v4();
    await _store.write(key: 'pharmacy-device', value: deviceId);
    return deviceId;
  }

  Future<void> _deviceProof() async {
    deviceProof =
        await _store.read(key: 'pharmacy-device-proof') ??
        base64Encode(SecretKeyData.random(length: 32).bytes);
    await _store.write(key: 'pharmacy-device-proof', value: deviceProof);
  }

  Future<String> _pinHash(String pin, List<int> salt) async => base64Encode(
    await (await Pbkdf2(
          macAlgorithm: Hmac.sha256(),
          iterations: 210000,
          bits: 256,
        ).deriveKey(secretKey: SecretKey(utf8.encode(pin)), nonce: salt))
        .extractBytes(),
  );

  Future<void> login(
    String email,
    String password, [
    String pin = '',
    String otp = '',
  ]) async {
    final trimmedEmail = email.trim();
    if (trimmedEmail.isEmpty || password.isEmpty) {
      throw ArgumentError('اكتب البريد الإلكتروني وكلمة المرور.');
    }
    final trimmedPin = pin.trim();
    final trimmedOtp = otp.trim();
    if (trimmedPin.isNotEmpty && !pinPattern.hasMatch(trimmedPin)) {
      throw ArgumentError('رمز الدخول السريع لازم يكون 4 أرقام أو أكتر.');
    }

    await SupabaseService.instance.ensureNormalizedClient();
    final client = SupabaseService.instance.client;
    if (client == null) {
      throw StateError('احفظ رابط المشروع والمفتاح العام الأول.');
    }
    if (client.auth.currentUser?.email != trimmedEmail) {
      factorId = null;
      enrollmentSecret = null;
      mfaRequired = false;
    }

    await client.auth.signInWithPassword(
      email: trimmedEmail,
      password: password,
    );
    final factors = await client.auth.mfa.listFactors();
    if (trimmedOtp.isNotEmpty) {
      final targetFactorId =
          factorId ?? (factors.totp.isNotEmpty ? factors.totp.first.id : null);
      if (targetFactorId == null) {
        throw StateError('الحساب ده ملوش تطبيق تحقق (Authenticator) متسجل.');
      }
      await client.auth.mfa.challengeAndVerify(
        factorId: targetFactorId,
        code: trimmedOtp,
      );
    }

    await device();
    await _deviceProof();

    late Map<String, dynamic> access;
    try {
      access = Map<String, dynamic>.from(
        await _rpc(
              'pharmacy_access',
              params: {'p_device': deviceId, 'p_secret': deviceProof},
            )
            as Map,
      );
    } on PostgrestException catch (e) {
      if (e.code == '42501' &&
          e.message.toLowerCase().contains('authenticator')) {
        mfaRequired = true;
        if (factors.totp.isNotEmpty) {
          factorId = factors.totp.first.id;
          enrollmentSecret = null;
          notifyListeners();
          throw StateError(
            'حساب المدير محتاج تأكيد: اكتب الكود المكوّن من ٦ أرقام من تطبيق المصادقة (Authenticator) واضغط دخول.',
          );
        }
        if (factorId == null || enrollmentSecret == null) {
          // A previous enrollment that was never verified (app closed before
          // the first 6-digit code) blocks a fresh enroll; drop stale ones.
          for (final stale in factors.all.where(
            (f) =>
                f.factorType == FactorType.totp &&
                f.status == FactorStatus.unverified,
          )) {
            try {
              await client.auth.mfa.unenroll(stale.id);
            } catch (_) {}
          }
          final enrolled = await client.auth.mfa.enroll(
            factorType: FactorType.totp,
          );
          factorId = enrolled.id;
          enrollmentSecret = enrolled.totp?.secret;
        }
        notifyListeners();
        throw StateError(
          'اربط حساب المدير بتطبيق المصادقة (Authenticator): ضيف الكود السري اللي ظاهر قدامك في التطبيق، وبعدها اكتب الكود المكوّن من ٦ أرقام.',
        );
      }
      throw StateError(
        firstRunAccessMessage(e.code, e.message) ?? userErrorText(e),
      );
    }

    final isCounter = access['counter'] == true;
    access['counter'] = isCounter;
    access['email'] ??= email;
    _access = access;
    online = true;
    demo = false;
    mfaRequired = false;
    enrollmentSecret = null;
    factorId = null;
    handoverCode = null;

    final now = _clock().toUtc();
    _until = now.add(offlineWindow);
    _lastSeenUtc = now;
    _remainingAtStart = offlineWindow;
    _sessionWatch
      ..reset()
      ..start();
    await _recordClockHighWatermark(now);

    String? pinHash;
    String? saltB64;
    if (trimmedPin.isNotEmpty) {
      final salt = SecretKeyData.random(length: 16).bytes;
      pinHash = await _pinHash(trimmedPin, salt);
      saltB64 = base64Encode(salt);
    } else {
      final existingRaw = await _store.read(key: 'pharmacy-offline');
      if (existingRaw != null) {
        try {
          final existing = jsonDecode(existingRaw) as Json;
          if (existing['user_id'] == access['user_id'] &&
              existing['pharmacy_id'] == access['pharmacy_id'] &&
              (existing['pin_hash'] as String? ?? '').isNotEmpty &&
              (existing['salt'] as String? ?? '').isNotEmpty) {
            pinHash = existing['pin_hash'] as String;
            saltB64 = existing['salt'] as String;
          }
        } catch (_) {}
      }
    }

    if (pinHash != null && saltB64 != null) {
      await _store.write(
        key: 'pharmacy-offline',
        value: jsonEncode({
          ...access,
          'counter': isCounter,
          'until': _until!.toUtc().toIso8601String(),
          'verified_at': now.toUtc().toIso8601String(),
          'email': email,
          'pin_hash': pinHash,
          'salt': saltB64,
        }),
      );
    } else {
      await _store.delete(key: 'pharmacy-offline');
    }

    await _store.delete(key: 'pharmacy-pin-failures');
    if (pinHash != null && saltB64 != null) {
      await _saveProfile({
        ...access,
        'counter': isCounter,
        'until': _until!.toUtc().toIso8601String(),
        'verified_at': now.toUtc().toIso8601String(),
        'email': email,
        'pin_hash': pinHash,
        'salt': saltB64,
        'refresh_token': client.auth.currentSession?.refreshToken,
      });
    }
    await _open();
    await sync();
  }

  // ---------------------------------------------------------------------
  // Quick switch: remembered device profiles (تذكر هذا الجهاز)
  // ---------------------------------------------------------------------

  /// People who signed in on this device with a quick PIN. Kept in the OS
  /// secure storage: no password, only a PIN hash and that person's
  /// Supabase refresh token (the device stays signed in across restarts).
  Future<List<Json>> savedProfiles() async {
    final String? raw;
    final String? legacy;
    try {
      raw = await _store.read(key: profilesKey);
      // Older installs kept one profile under 'pharmacy-offline'.
      legacy = raw == null ? await _store.read(key: 'pharmacy-offline') : null;
    } catch (_) {
      // Secure storage unavailable: no quick switch, full sign-in still works.
      return [];
    }
    if (raw == null) {
      if (legacy == null) return [];
      try {
        return [Map<String, dynamic>.from(jsonDecode(legacy) as Map)];
      } catch (_) {
        return [];
      }
    }
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveProfile(Json profile) async {
    final list = await savedProfiles();
    list.removeWhere(
      (p) =>
          p['user_id'] == profile['user_id'] &&
          p['pharmacy_id'] == profile['pharmacy_id'],
    );
    list.insert(0, profile);
    await _store.write(key: profilesKey, value: jsonEncode(list));
  }

  /// Removes a remembered person from this device (e.g. staff left).
  Future<void> forgetProfile(String userId) async {
    final list = await savedProfiles()
      ..removeWhere((p) => p['user_id'] == userId);
    await _store.write(key: profilesKey, value: jsonEncode(list));
    notifyListeners();
  }

  /// Keeps the stored refresh token current so quick unlock can go online.
  Future<void> _rememberRefreshToken() async {
    final userId = _access?['user_id'];
    final token =
        SupabaseService.instance.client?.auth.currentSession?.refreshToken;
    if (userId == null || token == null || demo) return;
    final list = await savedProfiles();
    final i = list.indexWhere(
      (p) =>
          p['user_id'] == userId && p['pharmacy_id'] == _access?['pharmacy_id'],
    );
    if (i < 0 || list[i]['refresh_token'] == token) return;
    list[i] = {...list[i], 'refresh_token': token};
    await _store.write(key: profilesKey, value: jsonEncode(list));
  }

  /// دخول سريع برمز 4 أرقام: checks the PIN on this device, then resumes
  /// that person's own cloud session (same RLS / aal2 MFA rules as a full
  /// login, because it is the same Supabase session). Without internet it
  /// falls back to the 24-hour offline window. A new device always needs
  /// the full email + password login first.
  Future<void> quickUnlock(String userId, String pin) async {
    final profiles = await savedProfiles();
    final profile = profiles.where((p) => p['user_id'] == userId).firstOrNull;
    if (profile == null) {
      throw StateError('الحساب ده مش محفوظ على الجهاز. سجّل الدخول بالإيميل.');
    }
    if (repository != null) await lock();
    final token = profile['refresh_token'] as String?;
    final offline = Map<String, dynamic>.from(profile)..remove('refresh_token');
    await _store.write(key: 'pharmacy-offline', value: jsonEncode(offline));
    // Verify the PIN locally first, before touching the network.
    await _verifyPin(offline, pin);
    final client = SupabaseService.instance.client;
    if (token != null && client != null) {
      try {
        await client.auth.setSession(token);
        await device();
        await _deviceProof();
        final access = Map<String, dynamic>.from(
          await _rpc(
                'pharmacy_access',
                params: {'p_device': deviceId, 'p_secret': deviceProof},
              )
              as Map,
        );
        if (access['user_id'] != userId) {
          throw StateError('الجلسة المحفوظة بتاعة حساب تاني.');
        }
        access['counter'] = access['counter'] == true;
        final now = _clock().toUtc();
        _access = {...offline, ...access};
        online = true;
        demo = false;
        mfaRequired = false;
        _until = now.add(offlineWindow);
        _lastSeenUtc = now;
        _remainingAtStart = offlineWindow;
        _sessionWatch
          ..reset()
          ..start();
        await _recordClockHighWatermark(now);
        final refreshed = {
          ...offline,
          ...access,
          'until': _until!.toIso8601String(),
          'verified_at': now.toIso8601String(),
        };
        await _store.write(
          key: 'pharmacy-offline',
          value: jsonEncode(refreshed),
        );
        await _saveProfile({
          ...refreshed,
          'refresh_token': client.auth.currentSession?.refreshToken ?? token,
        });
        await _open();
        unawaited(sync());
        return;
      } catch (e) {
        if (isOwnerMfaError(e)) {
          // Same session, just not verified on this device yet: open the
          // pharmacy and let the owner type the 6-digit code once.
          await unlock(pin, true);
          mfaRequired = true;
          if (!_disposed) notifyListeners();
          return;
        }
        if (!isConnectionError(e)) {
          // Revoked token, changed password/role, or MFA no longer valid.
          await _saveProfile({...profile, 'refresh_token': null});
          throw StateError(
            'الجلسة المحفوظة انتهت. سجّل الدخول بالإيميل وكلمة السر مرة واحدة.',
          );
        }
        // No internet: continue with the offline window below.
      }
    }
    await unlock(pin, true);
  }

  Future<void> _verifyPin(Json access, String pin) async {
    final savedHash = access['pin_hash'] as String? ?? '';
    final savedSalt = access['salt'] as String? ?? '';
    if (savedHash.isEmpty || savedSalt.isEmpty) {
      throw StateError(
        'الدخول السريع مش متفعّل للحساب ده. سجّل الدخول بالإيميل وحدد رمز 4 أرقام.',
      );
    }
    final trimmed = pin.trim();
    if (!pinPattern.hasMatch(trimmed)) {
      throw StateError('اكتب رمز الدخول السريع (4 أرقام).');
    }
    if (await _pinHash(trimmed, base64Decode(savedSalt)) != savedHash) {
      final failRaw = await _store.read(key: 'pharmacy-pin-failures');
      final failures = (int.tryParse(failRaw ?? '') ?? 0) + 1;
      if (failures >= maxPinFailures) {
        await _store.delete(key: 'pharmacy-offline');
        await _store.delete(key: 'pharmacy-pin-failures');
        await forgetProfile(access['user_id'] as String? ?? '');
        throw StateError(
          'محاولات خاطئة كتير. الدخول السريع اتلغى على الجهاز ده — سجّل الدخول بالإيميل وكلمة السر.',
        );
      }
      await _store.write(key: 'pharmacy-pin-failures', value: '$failures');
      throw StateError(
        'الرمز غلط (باقي ${maxPinFailures - failures} محاولات).',
      );
    }
    await _store.delete(key: 'pharmacy-pin-failures');
  }

  /// Gets the owner's Authenticator ready on this device: finds the verified
  /// factor, or starts a fresh enrollment (secret + otpauth link) when the
  /// account has none yet. Returns true when a new enrollment was started.
  Future<bool> prepareOwnerMfa() async {
    final client = SupabaseService.instance.client;
    if (client == null) throw StateError('مفيش اتصال بالسيرفر.');
    final factors = await client.auth.mfa.listFactors();
    if (factors.totp.isNotEmpty) {
      factorId = factors.totp.first.id;
      enrollmentSecret = null;
      enrollmentUri = null;
      notifyListeners();
      return false;
    }
    for (final stale in factors.all.where(
      (f) =>
          f.factorType == FactorType.totp &&
          f.status == FactorStatus.unverified,
    )) {
      try {
        await client.auth.mfa.unenroll(stale.id);
      } catch (_) {}
    }
    final enrolled = await client.auth.mfa.enroll(
      factorType: FactorType.totp,
      friendlyName: 'Pharmacy owner',
    );
    factorId = enrolled.id;
    enrollmentSecret = enrolled.totp?.secret;
    enrollmentUri = enrolled.totp?.uri;
    notifyListeners();
    return true;
  }

  /// Verifies the 6-digit Authenticator code for the current session. The
  /// verified (aal2) session is saved for quick unlock, so this device does
  /// not ask again; other devices verify once each with the same app.
  Future<void> verifyOwnerMfa(String code) async {
    final trimmed = code.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(trimmed)) {
      throw StateError('اكتب الكود المكوّن من ٦ أرقام من تطبيق المصادقة.');
    }
    final client = SupabaseService.instance.client;
    if (client == null) throw StateError('مفيش اتصال بالسيرفر.');
    if (factorId == null) await prepareOwnerMfa();
    try {
      await client.auth.mfa.challengeAndVerify(
        factorId: factorId!,
        code: trimmed,
      );
    } on AuthException catch (e) {
      if (isConnectionError(e)) rethrow;
      throw StateError(
        'الكود غلط أو وقته خلص. استني الكود الجديد في التطبيق وجرّب تاني.',
      );
    }
    mfaRequired = false;
    enrollmentSecret = null;
    enrollmentUri = null;
    message = null;
    await _rememberRefreshToken();
    notifyListeners();
    await sync();
  }

  /// Sensitive admin settings ask for the full password again.
  Future<void> reauthenticate(String password) async {
    if (demo) return;
    if (password.isEmpty) {
      throw ArgumentError('اكتب كلمة المرور الأول.');
    }
    final client = SupabaseService.instance.client;
    final email = userEmail;
    if (client == null || email.isEmpty) {
      throw StateError('اتصل بالإنترنت الأول علشان تفتح الإعدادات الحساسة.');
    }
    final url = SupabaseService.instance.currentUrl;
    final anonKey = SupabaseService.instance.currentAnonKey;
    if (url != null && anonKey != null) {
      final temp = SupabaseClient(
        url,
        anonKey,
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      );
      try {
        await temp.auth.signInWithPassword(email: email, password: password);
      } finally {
        await temp.dispose();
      }
      return;
    }
    await client.auth.signInWithPassword(email: email, password: password);
    await _rememberRefreshToken();
  }

  Future<void> unlock([String pin = '', bool pinVerified = false]) async {
    final saved = await _store.read(key: 'pharmacy-offline');
    if (saved == null) {
      throw StateError(
        'سجّل الدخول بالإيميل وكلمة السر مرة واحدة على الجهاز ده وحدد رمز دخول سريع (4 أرقام).',
      );
    }
    final access = jsonDecode(saved) as Json;
    access['counter'] = access['counter'] == true;
    final savedRole = access['role'] as String?;
    if (savedRole != 'owner' && savedRole != 'staff') {
      throw StateError('صلاحية الدخول بدون إنترنت مش صحيحة. ادخل وانت متصل.');
    }

    final untilRaw = DateTime.tryParse(access['until'] as String? ?? '');
    if (untilRaw == null) {
      throw StateError('صلاحية الدخول بدون إنترنت انتهت. ادخل وانت متصل.');
    }
    final verifiedAt = DateTime.tryParse(
      access['verified_at'] as String? ?? '',
    );
    if (verifiedAt == null) {
      throw StateError('صلاحية الدخول بدون إنترنت انتهت. ادخل وانت متصل.');
    }
    var effectiveUntil = untilRaw;
    final cap = verifiedAt.add(offlineWindow);
    if (cap.isBefore(effectiveUntil)) {
      effectiveUntil = cap;
    }
    final nowUtc = _clock().toUtc();
    if (nowUtc.isBefore(verifiedAt.toUtc().subtract(clockSkewTolerance))) {
      throw StateError(
        'Device clock moved backwards. Restore system time and sign in online.',
      );
    }
    final hwmRaw = await _store.read(key: 'pharmacy-clock-hwm');
    final hwm = DateTime.tryParse(hwmRaw ?? '')?.toUtc();
    if (hwm != null && nowUtc.isBefore(hwm.subtract(clockSkewTolerance))) {
      throw StateError(
        'Device clock moved backwards. Restore system time and sign in online.',
      );
    }
    if (!nowUtc.isBefore(effectiveUntil.toUtc())) {
      throw StateError(
        'انتهت مدة الدخول بدون إنترنت (24 ساعة). اتصل بالإنترنت وادخل بالرمز تاني.',
      );
    }

    if (!pinVerified) await _verifyPin(access, pin);
    await _recordClockHighWatermark(nowUtc);

    _access = access;
    online = false;
    demo = false;
    mfaRequired = false;
    _until = effectiveUntil;
    _lastSeenUtc = nowUtc;
    _remainingAtStart = effectiveUntil.toUtc().difference(nowUtc);
    _sessionWatch
      ..reset()
      ..start();
    await device();
    await _deviceProof();
    await _open();
  }

  void authorize() {
    if (demo) return;
    final nowUtc = _clock().toUtc();
    if (_until == null || !nowUtc.isBefore(_until!.toUtc())) {
      Future<void>.microtask(lock);
      throw StateError(
        'Offline authorization expired (24-hour limit). Sign in online to continue.',
      );
    }
    if (_lastSeenUtc != null &&
        nowUtc.isBefore(_lastSeenUtc!.subtract(clockSkewTolerance))) {
      Future<void>.microtask(lock);
      throw StateError(
        'Device clock moved backwards. Restore system time and sign in online.',
      );
    }
    if (_remainingAtStart != null &&
        _sessionWatch.isRunning &&
        _sessionWatch.elapsed >= _remainingAtStart!) {
      Future<void>.microtask(lock);
      throw StateError(
        'Offline authorization expired (24-hour limit). Sign in online to continue.',
      );
    }
    if (_lastSeenUtc == null || nowUtc.isAfter(_lastSeenUtc!)) {
      _lastSeenUtc = nowUtc;
    }
  }

  void _scheduleExpiryTimer() {
    _expiryTimer?.cancel();
    if (demo || _until == null) return;
    final remaining = _until!.toUtc().difference(_clock().toUtc());
    if (remaining <= Duration.zero) {
      _expiryTimer = Timer(Duration.zero, lock);
    } else {
      _expiryTimer = Timer(remaining, lock);
    }
  }

  Future<void> _refreshOfflineWindow(Json access) async {
    final now = _clock().toUtc();
    _until = now.add(offlineWindow);
    _lastSeenUtc = now;
    _remainingAtStart = offlineWindow;
    _sessionWatch
      ..reset()
      ..start();
    await _recordClockHighWatermark(now);
    final saved = await _store.read(key: 'pharmacy-offline');
    if (saved != null) {
      try {
        final existing = jsonDecode(saved) as Json;
        if (existing['user_id'] == access['user_id'] &&
            existing['pharmacy_id'] == access['pharmacy_id']) {
          await _store.write(
            key: 'pharmacy-offline',
            value: jsonEncode({
              ...existing,
              'role': access['role'] ?? existing['role'],
              'email': access['email'] ?? existing['email'],
              'display_name':
                  access['display_name'] ?? existing['display_name'],
              'counter': access['counter'] == true,
              'until': _until!.toUtc().toIso8601String(),
              'verified_at': now.toUtc().toIso8601String(),
            }),
          );
        }
      } catch (_) {}
    }
    _scheduleExpiryTimer();
  }

  Future<void> _open({bool notify = true}) async {
    final old = repository;
    old?.dispose();
    final access = _access!;
    final ns = '${access['pharmacy_id']}-${access['user_id']}';
    if (old != null && !identical(old.db, _warmDb)) {
      await old.db.close();
    }
    if (_warmDb != null && _warmDbNamespace != ns) {
      await _warmDb!.close();
      _warmDb = null;
      _warmDbNamespace = null;
    }
    final isCounter = access['counter'] == true;
    if (isCounter && !demo) {
      await _checkCounterCaches(
        access['pharmacy_id'] as String,
        access['user_id'] as String,
      );
    }
    final db = (_warmDb != null && _warmDbNamespace == ns)
        ? _warmDb!
        : await _openDatabase(ns);
    _warmDb = db;
    _warmDbNamespace = ns;
    repository = PharmacyRepository(
      db,
      actorId: access['user_id'] as String,
      actorEmail: access['email'] as String? ?? '',
      actorName: access['display_name'] as String? ?? '',
      deviceId: deviceId,
      deviceProof: deviceProof,
      pharmacyId: access['pharmacy_id'] as String,
      counter: isCounter,
      owner: access['role'] == 'owner',
      sourceApp: AppIdentity.id,
      authorize: authorize,
      administrativeOnline: () => online || demo,
    );
    SupabaseService.instance.repository = repository;
    await repository!.reload();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => sync());
    _scheduleExpiryTimer();
    enrollmentSecret = null;
    if (notify) notifyListeners();
  }

  Future<void> _flushOutbox(PharmacyRepository repo) async {
    for (final row in await repo.db.queue()) {
      if (row['state'] == 'synced') continue;
      if (row['state'] == 'attention') {
        throw StateError(
          'فيه حركة قديمة السيرفر رفضها. افتح «حركات محتاجة مراجعة» وحلّها الأول، وبعدها الباقي هيترفع.',
        );
      }
      try {
        if ((row['command'] as Json)['operation'] == 'attachment') {
          await SupabaseService.instance.uploadAttachment(row['id'] as String);
        }
        await _rpc('pharmacy_apply', params: {'p_command': row['command']});
        await repo.db.state(row['id'] as String, 'synced');
      } on PostgrestException catch (e) {
        if (!isOwnerMfaError(e) &&
            ['40001', '23514', '42501', 'P0001'].contains(e.code)) {
          await repo.db.state(row['id'] as String, 'attention', e.message);
        }
        rethrow;
      }
    }
    await repo.db.pruneSyncedOutbox(now: _clock());
  }

  Future<void> retryOutboxCommand(String id) async {
    final repo = repository;
    if (repo == null) return;
    await repo.db.state(id, 'pending');
    await repo.reload();
    await sync();
  }

  Future<void> dismissOutboxCommand(String id) async {
    final repo = repository;
    if (repo == null) return;
    if (!repo.owner) {
      throw StateError('محتاج صلاحية المدير.');
    }
    await repo.db.removeOutbox(id);
    await repo.reload();
  }

  Future<void> releaseCounter() async {
    final repo = repository, client = SupabaseService.instance.client;
    if (repo == null || demo || (_rpcOverride == null && client == null)) {
      throw StateError('ادخل بحساب مدير الصيدلية وانت متصل الأول.');
    }
    if (!repo.owner) {
      throw StateError('محتاج صلاحية المدير.');
    }
    if (!repo.counter) {
      throw StateError('الجهاز ده مش هو الكاشير الشغال دلوقتي.');
    }
    switchingCounter = true;
    notifyListeners();
    try {
      await _flushOutbox(repo);
      final pending = (await repo.db.queue())
          .where((r) => r['state'] != 'synced')
          .length;
      if (pending > 0) {
        throw StateError(
          'فيه حركات لسه ما اترفعتش. اتصل بالإنترنت وزامن الأول، وبعدها اقفل الكاشير.',
        );
      }
      await _rpc(
        'pharmacy_access',
        params: {'p_device': deviceId, 'p_secret': deviceProof, 'p_pending': 0},
      );
      await _store.delete(key: 'pharmacy-offline');
      // Only drop the counter flag locally once the server has released it;
      // otherwise the next sync sees a role mismatch and forces a sign-in.
      final res = await _rpc(
        'pharmacy_release_counter',
        params: {'p_device': deviceId, 'p_secret': deviceProof},
      );
      _access = {...?_access, 'counter': false};
      handoverCode = (res as Map)['code'] as String?;
      await lock(preserveHandoverCode: true);
    } finally {
      switchingCounter = false;
      notifyListeners();
    }
  }

  /// Frees counter slots held by devices that are not open right now (old
  /// installs, closed PCs), then makes this device a counter.
  Future<void> freeSlotsAndClaimCounter() async {
    final repo = repository;
    if (repo == null || demo) {
      throw StateError('ادخل بحساب مدير الصيدلية وانت متصل الأول.');
    }
    if (!repo.owner) {
      throw StateError('محتاج صلاحية المدير.');
    }
    await _rpc(
      'pharmacy_free_counter_slots',
      params: {'p_device': deviceId, 'p_secret': deviceProof},
    );
    await claimCounter();
  }

  Future<void> claimCounter({String? code}) async {
    final repo = repository, client = SupabaseService.instance.client;
    if (repo == null || demo || (_rpcOverride == null && client == null)) {
      throw StateError('ادخل بحساب مدير الصيدلية وانت متصل الأول.');
    }
    if (!repo.owner) {
      throw StateError('محتاج صلاحية المدير.');
    }
    if (repo.counter) return;

    switchingCounter = true;
    notifyListeners();
    try {
      final hasPending = (await repo.db.queue()).any(
        (r) => r['state'] != 'synced',
      );
      if (hasPending) {
        throw StateError(
          'فيه حركات على الجهاز ده لسه ما اترفعتش. زامن الأول، وبعدها شغّل الكاشير.',
        );
      }
      final trimmed = code
          ?.trim()
          .replaceAll(RegExp(r'''^["'\s]+|["'\s]+$'''), '')
          .toLowerCase();
      if (trimmed != null &&
          trimmed.isNotEmpty &&
          !RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
          ).hasMatch(trimmed)) {
        throw StateError(
          'كود التبديل غير صحيح؛ انسخه كامل من التطبيق السابق. / '
          'Invalid handover code; copy it exactly from the previous app.',
        );
      }
      final res = Map<String, dynamic>.from(
        await _rpc(
              'pharmacy_claim_counter',
              params: {
                'p_device': deviceId,
                'p_secret': deviceProof,
                if (trimmed != null && trimmed.isNotEmpty) 'p_code': trimmed,
              },
            )
            as Map,
      );
      _access = res;
      handoverCode = null;
      await _refreshOfflineWindow(res);
      await _open();
    } finally {
      switchingCounter = false;
      notifyListeners();
    }
    await sync();
  }

  Future<void> sync() async {
    final repo = repository, client = SupabaseService.instance.client;
    if (repo == null ||
        demo ||
        (_rpcOverride == null && client == null) ||
        syncing ||
        switchingCounter ||
        repo.busy) {
      return;
    }
    syncing = true;
    notifyListeners();
    // Set when the server turned this device into a counter (or back into a
    // review device). The repository is reopened after this sync finishes so
    // selling and imports unlock without signing in again.
    var reopenForCounterChange = false;
    try {
      await DailyBackupService.run(repo);
      backupMessage = null;
    } catch (e) {
      backupMessage = 'Backup needs attention: $e';
    }
    try {
      var access = Map<String, dynamic>.from(
        await _rpc(
              'pharmacy_access',
              params: {
                'p_device': deviceId,
                'p_secret': deviceProof,
                'p_pending': repo.counter
                    ? (await repo.db.queue())
                          .where((r) => r['state'] != 'synced')
                          .length
                    : null,
              },
            )
            as Map,
      );
      if (access['user_id'] != _access?['user_id'] ||
          access['pharmacy_id'] != _access?['pharmacy_id'] ||
          access['role'] != _access?['role']) {
        _until = _clock();
        await _store.delete(key: 'pharmacy-offline');
        throw StateError('الصلاحيات اتغيرت. ادخل تاني.');
      }
      if ((access['counter'] == true) != repo.counter) {
        _access = {...?_access, ...access};
        await _refreshOfflineWindow(access);
        reopenForCounterChange = true;
        return;
      }
      repo.check();
      await _flushOutbox(repo);
      if (repo.counter) {
        access = Map<String, dynamic>.from(
          await _rpc(
                'pharmacy_access',
                params: {
                  'p_device': deviceId,
                  'p_secret': deviceProof,
                  'p_pending': (await repo.db.queue())
                      .where((r) => r['state'] != 'synced')
                      .length,
                },
              )
              as Map,
        );
      }
      var cursor =
          (await repo.db.get('sync-meta'))?['cursor'] as String? ?? '0';
      final snapshot = <Json>[];
      while (true) {
        final records =
            (await _rpc(
                      'pharmacy_snapshot',
                      params: {
                        'p_after': cursor,
                        'p_limit': 200,
                        'p_device': deviceId,
                        'p_secret': deviceProof,
                      },
                    )
                    as List)
                .cast<Map>();
        if (records.isEmpty) break;
        snapshot.addAll(records.map((r) => Map<String, dynamic>.from(r)));
        cursor = records.last['cursor'] as String;
      }
      await repo.mergeSnapshot(
        snapshot,
        _clock().toUtc().toIso8601String(),
        cursor: cursor,
        access: access,
      );
      for (final attachment in await repo.db.list('attachment')) {
        if (attachment['bytes'] == null) {
          await SupabaseService.instance.attachmentBytes(
            attachment['id'] as String,
          );
        }
      }
      if (repo.owner) {
        final usage = await repo.db.get('usage-meta');
        if (usage == null ||
            _clock()
                    .difference(DateTime.parse(usage['at'] as String))
                    .inMinutes >=
                5) {
          final current = Map<String, dynamic>.from(
            await _rpc(
                  'pharmacy_usage',
                  params: {'p_device': deviceId, 'p_secret': deviceProof},
                )
                as Map,
          );
          await repo.db.put('meta', {'id': 'usage-meta', ...current});
        }
      }
      _access = {...?_access, ...access};
      await _refreshOfflineWindow(access);
      await _rememberRefreshToken();
      online = true;
      message = null;
    } catch (e, st) {
      debugPrint('[sync] failed: $e');
      debugPrintStack(stackTrace: st, maxFrames: 6);
      // Only a real connection failure means "offline". When the server
      // answered but refused something (a conflict, a rejected command), the
      // device is still connected: keep it online and surface the reason.
      final unreachable = isConnectionError(e);
      final needsMfa = isOwnerMfaError(e);
      final authLost =
          !needsMfa &&
          (e is AuthException ||
              (e is PostgrestException &&
                  ['42501', 'PGRST301', 'PGRST303'].contains(e.code)));
      online = !unreachable && !authLost;
      message = syncIssueText(e);
      if (needsMfa) {
        // The owner's cloud session is not verified with the Authenticator
        // on this device yet. Keep working locally and ask for the code once
        // (OwnerMfaBanner) instead of locking the screen in a loop.
        mfaRequired = true;
      }
      if (authLost) {
        _until = _clock();
        await _store.delete(key: 'pharmacy-offline');
      }
    } finally {
      syncing = false;
      await repo.reload();
      notifyListeners();
      if (!demo &&
          _until != null &&
          !_clock().toUtc().isBefore(_until!.toUtc())) {
        await lock();
      } else if (reopenForCounterChange &&
          !_disposed &&
          identical(repository, repo)) {
        await _open();
        unawaited(sync());
      }
    }
  }

  Future<void> openDemo() async {
    demo = true;
    online = false;
    _until = _clock().add(offlineWindow);
    await device();
    await _deviceProof();
    _access = {
      'pharmacy_id': 'demo',
      'user_id': 'demo',
      'counter': true,
      'role': 'owner',
    };
    await _open();
    final repo = repository!;
    if (repo.products.isEmpty) {
      await SandboxSeed.seed(repo, now: _clock());
    }
    notifyListeners();
  }

  /// "مسح بيانات التجربة والبدء ببيانات الصيدلية الفعلية": wipes the local
  /// sandbox database (it never synced anywhere) and returns to sign-in.
  Future<void> resetSandbox() async {
    final repo = repository;
    if (!demo || repo == null) {
      throw StateError('مسح بيانات التجربة متاح بس وانت جوه وضع التجربة.');
    }
    await repo.db.customStatement('DELETE FROM records');
    await repo.db.customStatement('DELETE FROM outbox');
    demo = false;
    await lock();
  }

  /// Leaves the local demo and returns to sign-in.
  Future<void> leaveDemo() async {
    await lock();
    demo = false;
    if (!_disposed) notifyListeners();
  }

  Future<void> lock({bool preserveHandoverCode = false}) async {
    if (_disposed) return;
    if (syncing || repository?.busy == true) {
      _expiryTimer?.cancel();
      _expiryTimer = Timer(const Duration(seconds: 1), () {
        lock(preserveHandoverCode: preserveHandoverCode);
      });
      return;
    }
    _timer?.cancel();
    _expiryTimer?.cancel();
    final old = repository;
    repository = null;
    SupabaseService.instance.repository = null;
    old?.dispose();
    if (demo || _warmDbNamespace == 'demo-demo') {
      if (old != null && !identical(old.db, _warmDb)) {
        await old.db.close();
      }
      await _warmDb?.close();
      _warmDb = null;
      _warmDbNamespace = null;
    } else if (old != null && !identical(old.db, _warmDb)) {
      await old.db.close();
    }
    if (!preserveHandoverCode) handoverCode = null;
    _sessionWatch
      ..stop()
      ..reset();
    _lastSeenUtc = null;
    _remainingAtStart = null;
    mfaRequired = false;
    factorId = null;
    enrollmentSecret = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _expiryTimer?.cancel();
    unawaited(_warmDb?.close());
    _warmDb = null;
    _warmDbNamespace = null;
    super.dispose();
  }
}

/// Translates server access errors that happen before the pharmacy is fully
/// set up into instructions the owner can act on. Returns null when the error
/// is not a first-run/setup problem.
String? firstRunAccessMessage(String? code, String message) {
  final lower = message.toLowerCase();
  if (code == '42501' && lower.contains('membership')) {
    return 'هذا الحساب غير مسجل كعضو في الصيدلية بعد. سجّل المالك أولاً في جدول '
        'pharmacy_private.members (انظر docs/OPERATIONS.md) ثم سجّل الدخول مرة أخرى.'
        'pharmacy_private.members (see docs/OPERATIONS.md), then sign in again.';
  }
  if (code == '42501' && lower.contains('revoked')) {
    return 'تم إيقاف هذا الجهاز. اطلب من المالك إعادة تفعيله.';
  }
  if (code == 'PGRST202' ||
      (lower.contains('could not find the function') &&
          lower.contains('pharmacy_'))) {
    return 'قاعدة البيانات لم تُجهز بعد: شغّل ملف supabase/all_migrations_combined.sql أولاً.';
  }
  return null;
}

/// Friendly bilingual text for counter handover failures coming from
/// pharmacy_release_counter / pharmacy_claim_counter.
String counterHandoverMessage(Object error) {
  final raw = error is PostgrestException ? error.message : '$error';
  final lower = raw.toLowerCase();
  if (lower.contains('all counter slots are in use') ||
      lower.contains('release the other counter')) {
    return 'كل أماكن الكاشير مستخدمة. دوس «تفضية أماكن الأجهزة المقفولة» أو اقفل الكاشير من جهاز تاني.';
  }
  if (lower.contains('enter the handover code')) {
    return 'اكتب كود التبديل اللي طلع في التطبيق السابق.';
  }
  if (lower.contains('expired or already used')) {
    return 'كود التبديل انتهى (١٠ دقائق) أو اتستخدم. اعمل نقل جديد من الجهاز السابق.';
  }
  if (lower.contains('synchronize the active counter') ||
      lower.contains('pending')) {
    return 'فيه حركات لسه ما اترفعتش. اتصل بالإنترنت وزامن الأول.';
  }
  return userErrorText(error);
}

/// True when [error] means the cloud could not be reached at all (no network,
/// DNS failure, timeout), as opposed to the server answering with an error.
/// The server refused because the owner's session is not verified with the
/// Authenticator (aal2) yet.
bool isOwnerMfaError(Object error) =>
    error is PostgrestException &&
    error.code == '42501' &&
    error.message.toLowerCase().contains('authenticator');

bool isConnectionError(Object error) {
  if (error is TimeoutException) return true;
  if (error is AuthRetryableFetchException) return true;
  final text = '$error'.toLowerCase();
  return text.contains('socketexception') ||
      text.contains('failed host lookup') ||
      text.contains('connection refused') ||
      text.contains('connection closed') ||
      text.contains('connection reset') ||
      text.contains('network is unreachable') ||
      text.contains('clientexception') ||
      text.contains('handshakeexception');
}

/// Short, readable reason for a failed sync, shown in the status banner.
String syncIssueText(Object error) {
  if (isConnectionError(error)) {
    return 'مفيش اتصال بالإنترنت.';
  }
  final raw = (error is PostgrestException ? error.message : '$error')
      .replaceFirst(
        RegExp(
          r'^(?:(?:Bad state|Exception|StateError|ArgumentError|FormatException|Invalid argument\(s\)):\s*)+',
        ),
        '',
      )
      .trim();
  return arabicServerMessage(raw);
}

/// Server (Postgres) errors are written in English for logs. Show them in
/// Egyptian Arabic; unknown ones keep the original text after an Arabic lead
/// so support can still find it.
String arabicServerMessage(String raw) =>
    _knownArabicMessage(raw) ?? 'السيرفر رفض الحركة ($raw)';

/// Text to show the user for any caught error: Arabic, without Dart's
/// "Bad state:" / "Exception:" prefixes. Known English server and app
/// messages are translated; anything else keeps its text after an Arabic lead.
String userErrorText(Object error) {
  if (isConnectionError(error)) return 'مفيش اتصال بالإنترنت.';
  if (error is FormatException &&
      !RegExp(r'[\u0600-\u06FF]').hasMatch(error.message)) {
    return 'في خانة فيها رقم مش مكتوب صح. اكتب أرقام بس (مثلاً 2 أو 12.5) ومن غير حروف.';
  }
  final raw =
      (error is PostgrestException
              ? error.message
              : error is AuthException
              ? error.message
              : '$error')
          .replaceFirst(
            RegExp(
              r'^(?:(?:Bad state|Exception|StateError|ArgumentError|FormatException|Invalid argument\(s\)):\s*)+',
            ),
            '',
          )
          .trim();
  return _knownArabicMessage(raw) ??
      (error is PostgrestException
          ? 'السيرفر رفض الحركة ($raw)'
          : 'حصلت مشكلة: $raw');
}

String? _knownArabicMessage(String raw) {
  if (RegExp(r'[\u0600-\u06FF]').hasMatch(raw)) return raw;
  const known = {
    'owner authenticator verification required':
        'حساب المدير محتاج تأكيد مرة واحدة على الجهاز ده: دوس «تأكيد حساب المدير» واكتب الكود المكوّن من ٦ أرقام من تطبيق المصادقة (Authenticator).',
    'active staff membership required':
        'الحساب ده مش متسجّل في الصيدلية أو اتوقف. كلّم مدير الصيدلية.',
    'device is revoked or proof is invalid':
        'الجهاز ده اتلغى أو بياناته اتغيرت. اطلب من المدير يفعّله تاني.',
    'device proof required': 'بيانات الجهاز ناقصة. اقفل التطبيق وافتحه تاني.',
    'all counter slots are in use':
        'كل أماكن الكاشير مستخدمة. اقفل الكاشير من جهاز تاني الأول، أو زوّد العدد المسموح.',
    'pharmacy account required': 'الحركة دي محتاجة حساب مدير الصيدلية.',
    'numeric field overflow':
        'رقم في التقرير أكبر من المسموح على السيرفر. شغّل ملف تحديث قاعدة البيانات الأخير على Supabase وبعدها زامن تاني.',
    'version conflict':
        'الصنف اتعدّل من جهاز تاني في نفس الوقت. اعمل مزامنة وجرب تاني.',
    'command id reused with different content':
        'الحركة دي اتبعتت قبل كده ببيانات مختلفة. راجعها من «حركات محتاجة مراجعة».',
    'reconnect and verify the owner account':
        'اتصل بالإنترنت وادخل بحساب المدير الأول.',
    'confirm physical stock changes':
        'البيع وتعديل المخزون بيتعملوا من جهاز متفعّل ككاشير. فعّل الجهاز ده من الإعدادات ← أجهزة الكاشير.',
    'posted egp amounts require at most two decimal places':
        'المبلغ لازم يكون بحد أقصى رقمين بعد العلامة العشرية.',
    'checkout id already committed':
        'الفاتورة دي اتسجلت قبل كده ببيانات مختلفة. اطبع الفاتورة المحفوظة أو ابدأ فاتورة جديدة.',
    'manual items require a name':
        'البند اليدوي محتاج اسم وسعر أكبر من صفر وسبب وحساب مدير الصيدلية.',
    'device clock moved backwards':
        'ساعة الجهاز رجعت لورا. اظبط الوقت والتاريخ وسجّل الدخول وانت متصل بالإنترنت.',
    'offline authorization expired':
        'انتهت مدة الشغل بدون إنترنت (٢٤ ساعة). اتصل بالإنترنت وسجّل الدخول للمتابعة.',
    'named account needed for credit':
        'البيع الآجل أو الدفع الجزئي محتاج تختار حساب عميل الأول.',
    'invoice lines required': 'الفاتورة لازم يكون فيها صنف واحد على الأقل.',
    'positive quantity required': 'الكمية لازم تكون أكبر من صفر.',
    'invoice line total mismatch':
        'إجمالي الفاتورة أو المدفوع مش مطابق. راجع الخصم والمبلغ المدفوع.',
    'invoice/payment total mismatch':
        'إجمالي الفاتورة أو المدفوع مش مطابق. راجع الخصم والمبلغ المدفوع.',
    'invalid manual sale item':
        'بيانات البند اليدوي غير صحيحة أو محتاجة صلاحية المدير.',
    'invalid dispensing unit': 'وحدة البيع مش معروفة للصنف ده.',
    'unflagged stock override': 'رصيد التشغيلات اتغير. اعمل مزامنة وجرب تاني.',
    'batch allocation mismatch': 'رصيد التشغيلات اتغير. اعمل مزامنة وجرب تاني.',
    'stock movement does not match document':
        'رصيد التشغيلات اتغير. اعمل مزامنة وجرب تاني.',
    'user account not found in supabase auth':
        'الإيميل ده ملوش حساب في Supabase Authentication. اعمل الحساب هناك الأول وبعدها اربطه هنا.',
    'email address is required': 'اكتب البريد الإلكتروني للموظف.',
    'role must be owner or staff': 'اختار صلاحية صحيحة (مدير أو كاشير).',
    'user already belongs to another pharmacy':
        'الحساب ده مربوط بصيدلية تانية.',
    'cannot demote or deactivate the last active pharmacy manager':
        'مينفعش تلغي أو تغيّر صلاحية آخر مدير نشط للصيدلية.',
    'check name, price, pack units':
        'راجع الاسم والسعر ووحدات العلبة وإعدادات إعادة الطلب.',
    'invalid login credentials': 'الإيميل أو كلمة السر غلط.',
    'missing email or phone': 'اكتب البريد الإلكتروني وكلمة المرور.',
    'jwt expired': 'انتهت جلسة الدخول. سجّل الدخول تاني.',
    'invalid refresh token': 'انتهت جلسة الدخول. سجّل الدخول تاني.',
    'session_not_found': 'انتهت جلسة الدخول. سجّل الدخول تاني.',
    'email not confirmed': 'الإيميل لسه ما اتأكدش. افتح رسالة التأكيد الأول.',
    'invalid totp code': 'كود المصادقة غلط أو انتهى. اكتب الكود الجديد.',
    'another counter account has unsynchronized work':
        'فيه حساب تاني على الجهاز ده عنده حركات لسه ما اترفعتش. ادخل بالحساب ده وزامن الأول.',
    'expired or unverified dispensing batch':
        'السيرفر رفض بيع من تشغيلة منتهية. شغّل آخر تحديث لقاعدة البيانات أو راجع الصلاحية.',
    'owner permission required': 'الحركة دي محتاجة صلاحية المدير.',
    'physical transactions require the registered counter':
        'البيع واستلام البضاعة والاستيراد بيتعملوا من جهاز متفعّل ككاشير. فعّل الكاشير على الجهاز ده من الإعدادات.',
    'device not authorized': 'الجهاز ده مش مسموح له. اطلب من المدير يفعّله.',
    'supplier invoice already posted': 'فاتورة المورد دي اتسجلت قبل كده.',
    'posted documents are immutable':
        'الفاتورة المسجلة مينفعش تتعدل. اعمل مرتجع.',
    'stock command altered product metadata':
        'السيرفر رفض الحركة لأنها غيّرت بيانات الصنف مع الرصيد.',
    'return exceeds original quantity':
        'المرتجع أكبر من الكمية في الفاتورة الأصلية.',
    'price override requires owner permission':
        'تغيير السعر محتاج صلاحية المدير.',
    'product missing': 'الصنف مش موجود على السيرفر. اعمل مزامنة للأصناف الأول.',
    'unsupported command': 'السيرفر مش فاهم الحركة دي. حدّث قاعدة البيانات.',
  };
  final lower = raw.toLowerCase();
  for (final e in known.entries) {
    if (lower.contains(e.key)) return e.value;
  }
  return null;
}
