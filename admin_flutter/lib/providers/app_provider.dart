import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/constants.dart';
import '../core/supabase_service.dart';

class AppProvider extends ChangeNotifier {
  ThemeMode _themeMode = ThemeMode.light;
  Locale _locale = const Locale(
    'ar',
  ); // Default to Arabic for Egyptian/MENA pharmacy

  String _pharmacyName = AppDefaults.defaultPharmacyName;
  String _pharmacyPhone = AppDefaults.defaultPharmacyPhone;
  String _pharmacyAddress = AppDefaults.defaultPharmacyAddress;
  String _currency = AppDefaults.defaultCurrency;
  double receiptWidth = 80;
  bool _printReceiptsEnabled = false;

  String _supabaseUrl = AppDefaults.defaultSupabaseUrl;
  String _supabaseAnonKey = AppDefaults.defaultAnonKey;

  bool _isSupabaseOnline = false;
  bool _isConnecting = false;
  bool _loaded = false;
  bool _profileEdited = false;
  DateTime? _lastSyncTime;

  ThemeMode get themeMode => _themeMode;
  bool get isDarkMode => _themeMode == ThemeMode.dark;
  Locale get locale => _locale;
  bool get isArabic => _locale.languageCode == 'ar';
  bool get isLoaded => _loaded;

  String get pharmacyName => _pharmacyName;
  String get pharmacyPhone => _pharmacyPhone;
  String get pharmacyAddress => _pharmacyAddress;
  String get currency => _currency;
  bool get printReceiptsEnabled => _printReceiptsEnabled;

  String get supabaseUrl => _supabaseUrl;
  String get supabaseAnonKey => _supabaseAnonKey;

  bool get isSupabaseOnline => _isSupabaseOnline;
  bool get isConnecting => _isConnecting;
  DateTime? get lastSyncTime => _lastSyncTime;

  AppProvider() {
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();

    // Theme
    // The pharmacy uses one high-contrast white theme. An old dark-mode
    // preference from earlier versions is ignored.
    _themeMode = ThemeMode.light;
    await prefs.remove('is_dark_mode');

    // Language
    // The pharmacy UI is Arabic-only (RTL). An old 'en' preference is ignored.
    _locale = const Locale('ar');

    // Pharmacy Profile (do not overwrite edits made while SharedPreferences was loading)
    if (!_profileEdited) {
      _pharmacyName =
          prefs.getString('pharmacy_name') ?? AppDefaults.defaultPharmacyName;
      _pharmacyPhone =
          prefs.getString('pharmacy_phone') ?? AppDefaults.defaultPharmacyPhone;
      _pharmacyAddress =
          prefs.getString('pharmacy_address') ??
          AppDefaults.defaultPharmacyAddress;
    }
    _currency = 'EGP';
    receiptWidth = prefs.getDouble('receipt_width') == 58 ? 58 : 80;
    _printReceiptsEnabled = prefs.getBool('print_receipts_enabled') ?? false;

    // Supabase Credentials
    _supabaseUrl = SupabaseService.normalizeUrl(
      prefs.getString('supabase_url') ?? AppDefaults.defaultSupabaseUrl,
    );
    _supabaseAnonKey =
        (prefs.getString('supabase_anon_key') ?? AppDefaults.defaultAnonKey)
            .trim();
    if (!SupabaseService.isPublicKey(_supabaseAnonKey)) {
      _supabaseAnonKey = '';
      await prefs.remove('supabase_anon_key');
    }
    await prefs.remove('supabase_service_role_key');
    for (final key in prefs.getKeys().where(
      (k) =>
          RegExp(r'^sb-.*-auth-token$').hasMatch(k) ||
          k == 'supabase_persist_session',
    )) {
      await prefs.remove(key);
    }

    _loaded = true;
    notifyListeners();

    // Auto connect
    await connectSupabase();
  }

  /// Kept for older callers; the app always uses the white theme now.
  void toggleTheme() {}

  Future<void> setReceiptWidth(double width) async {
    if (width != 58 && width != 80) {
      throw ArgumentError('عرض الإيصال لازم يكون 58 أو 80 مم.');
    }
    receiptWidth = width;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setDouble(
      'receipt_width',
      width,
    );
  }

  Future<void> setPrintReceiptsEnabled(bool enabled) async {
    _printReceiptsEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('print_receipts_enabled', enabled);
  }

  /// Arabic-only UI: any other locale request is ignored.
  void setLocale(Locale loc) async {
    _locale = const Locale('ar');
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('language_code', loc.languageCode);
  }

  void toggleLanguage() {
    setLocale(
      _locale.languageCode == 'ar' ? const Locale('en') : const Locale('ar'),
    );
  }

  Future<void> updatePharmacyProfile({
    required String name,
    required String phone,
    required String address,
    required String currency,
  }) async {
    _profileEdited = true;
    final cleanName = name.trim().isEmpty
        ? AppDefaults.defaultPharmacyName
        : name.trim();
    final cleanPhone = phone.trim();
    final cleanAddress = address.trim();
    _pharmacyName = cleanName;
    _pharmacyPhone = cleanPhone;
    _pharmacyAddress = cleanAddress;
    _currency = 'EGP';
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pharmacy_name', cleanName);
    await prefs.setString('pharmacy_phone', cleanPhone);
    await prefs.setString('pharmacy_address', cleanAddress);
    await prefs.setString('currency', _currency);
  }

  Future<bool> connectSupabase({String? url, String? anonKey}) async {
    _isConnecting = true;
    notifyListeners();
    if (anonKey != null && !SupabaseService.isPublicKey(anonKey.trim())) {
      _isConnecting = false;
      notifyListeners();
      return false;
    }

    if (url != null) _supabaseUrl = SupabaseService.normalizeUrl(url);
    if (anonKey != null) _supabaseAnonKey = anonKey.trim();

    final success = await SupabaseService.instance.initialize(
      url: _supabaseUrl,
      anonKey: _supabaseAnonKey,
    );

    if (success) {
      final canPing = await SupabaseService.instance.testConnection();
      _isSupabaseOnline = canPing;
    } else {
      _isSupabaseOnline = false;
    }

    if (_isSupabaseOnline) _lastSyncTime = DateTime.now();
    _isConnecting = false;
    notifyListeners();

    // Save to preferences
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('supabase_url', _supabaseUrl);
    await prefs.setString('supabase_anon_key', _supabaseAnonKey);

    return success;
  }
}
