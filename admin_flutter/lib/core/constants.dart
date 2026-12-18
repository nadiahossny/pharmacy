import 'package:flutter/material.dart';

class AppColors {
  // Raw scales. Screens consume semantic roles from AppTheme instead.
  static const MaterialColor blue = MaterialColor(0xFF245F83, {
    50: Color(0xFFF0F6FA),
    100: Color(0xFFE0EDF5),
    200: Color(0xFFC1DCEC),
    300: Color(0xFF97C4DE),
    400: Color(0xFF66A5CA),
    500: Color(0xFF3983AD),
    600: Color(0xFF245F83),
    700: Color(0xFF1D506F),
    800: Color(0xFF173F59),
    900: Color(0xFF173449),
    950: Color(0xFF10222F),
  });
  static const MaterialColor orange = MaterialColor(0xFFD6A077, {
    50: Color(0xFFFEF7F0),
    100: Color(0xFFFAEBDD),
    200: Color(0xFFF0D6BF),
    300: Color(0xFFE8BB94),
    400: Color(0xFFD6A077),
    500: Color(0xFFBE8050),
    600: Color(0xFF9B6035),
    700: Color(0xFF784A27),
    800: Color(0xFF5C3823),
    900: Color(0xFF443225),
    950: Color(0xFF2C211A),
  });
  static const MaterialColor neutral = MaterialColor(0xFF6F7D83, {
    50: Color(0xFFF6F7F4),
    100: Color(0xFFEDF1F2),
    200: Color(0xFFD9E0E2),
    300: Color(0xFFB9C6CC),
    400: Color(0xFF94A5AD),
    500: Color(0xFF6F7D83),
    600: Color(0xFF4F6069),
    700: Color(0xFF37464E),
    800: Color(0xFF2A363D),
    900: Color(0xFF1E2A30),
    950: Color(0xFF171E22),
  });
  static const Color primary = Color(0xFF0F2942); // dark ink blue
  static const Color primaryDark = Color(0xFF1D506F);
  static const Color primaryLight = Color(0xFF8FC3E1);
  static const Color primaryAccent = Color(0xFFD6A077);
  static const Color primaryBgLight = Color(0xFFE0ECF7);

  // Secondary Accents
  static const Color secondary = primary;
  static const Color secondaryLight = primaryLight;
  static const Color accentOrange = Color(0xFFD6A077);
  static const Color orangeSurface = Color(0xFFFAEBDD);
  static const Color orangeText = Color(0xFF784A27);
  static const Color orangeSurfaceDark = Color(0xFF443225);
  static const Color orangeTextDark = Color(0xFFE8BB94);

  // Backgrounds & Surfaces - Light
  static const Color bgLight = Color(0xFFF8FAFC); // crisp cool off-white
  static const Color sidebar = Color(0xFF202830);
  static const Color sidebarText = Color(0xFFF1F5F9);
  static const Color sidebarMuted = Color(0xFFBDC9D4);
  static const Color sidebarSelected = Color(0xFF2D506B);
  static const Color surfaceLight = Colors.white;
  static const Color borderLight = Color(0xFFCBD5E1);
  static const Color controlBorderLight = Color(0xFF64748B);
  static const Color textDark = Color(0xFF0F172A); // ~17:1 on white
  static const Color textMutedLight = Color(0xFF334155); // ~10:1 on white

  // Backgrounds & Surfaces - Dark
  static const Color bgDark = Color(0xFF171E22);
  static const Color surfaceDark = Color(0xFF202A30);
  static const Color surfaceDarkElevated = Color(0xFF2A363D);
  static const Color borderDark = Color(0xFF43545D);
  static const Color controlBorderDark = Color(0xFF7F969F);
  static const Color textLight = Color(0xFFEDF3F6);
  static const Color textMutedDark = Color(0xFFB9C6CC);

  // Status Colors
  static const Color statusNew = Color(0xFF845006);
  static const Color statusConfirmed = primary;
  static const Color statusPreparing = statusNew;
  static const Color statusDelivery = primary;
  static const Color statusDelivered = Color(0xFF23613D);
  static const Color statusCancelled = Color(0xFFA83434);

  // Stock Status Colors
  static const Color inStock = statusDelivered;
  static const Color lowStock = statusNew;
  static const Color outOfStock = statusCancelled;

  static Color readableStatus(Color color, Brightness brightness) {
    return statusPalette(color, brightness).foreground;
  }

  static StatusColors status(BuildContext context, Color color) =>
      statusPalette(color, Theme.of(context).brightness);

  static StatusColors statusPalette(Color color, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    if (color == statusDelivered ||
        color == StatusColors.successDark.foreground) {
      return dark ? StatusColors.successDark : StatusColors.success;
    }
    if (color == statusCancelled ||
        color == StatusColors.errorDark.foreground) {
      return dark ? StatusColors.errorDark : StatusColors.error;
    }
    if (color == statusNew || color == StatusColors.warningDark.foreground) {
      return dark ? StatusColors.warningDark : StatusColors.warning;
    }
    return dark ? StatusColors.infoDark : StatusColors.info;
  }
}

@immutable
class StatusColors {
  final Color background, foreground, border, icon;
  const StatusColors(this.background, this.foreground, this.border, this.icon);
  static const success = StatusColors(
    Color(0xFFE9F5ED),
    Color(0xFF23613D),
    Color(0xFF43845A),
    Color(0xFF23613D),
  );
  static const warning = StatusColors(
    Color(0xFFFFF2D6),
    Color(0xFF845006),
    Color(0xFF986620),
    Color(0xFF845006),
  );
  static const error = StatusColors(
    Color(0xFFFCECEC),
    Color(0xFFA83434),
    Color(0xFFB84D4D),
    Color(0xFFA83434),
  );
  static const info = StatusColors(
    Color(0xFFE8F1F7),
    Color(0xFF245F83),
    Color(0xFF497C9B),
    Color(0xFF245F83),
  );
  static const successDark = StatusColors(
    Color(0xFF20392B),
    Color(0xFF97D5AC),
    Color(0xFF79B88F),
    Color(0xFF97D5AC),
  );
  static const warningDark = StatusColors(
    Color(0xFF44351C),
    Color(0xFFF1C679),
    Color(0xFFD7AC60),
    Color(0xFFF1C679),
  );
  static const errorDark = StatusColors(
    Color(0xFF45292B),
    Color(0xFFF4A4A4),
    Color(0xFFD78888),
    Color(0xFFF4A4A4),
  );
  static const infoDark = StatusColors(
    Color(0xFF263F4F),
    Color(0xFFB7DCF2),
    Color(0xFF8FC3E1),
    Color(0xFFB7DCF2),
  );
}

class AppDefaults {
  static const String appName = 'PharmaSys';
  static const String defaultPharmacyName = 'الصيدلية';
  static const String defaultPharmacyPhone = '';
  static const String defaultPharmacyAddress = '';
  static const String defaultCurrency = 'EGP';

  // Default connection credentials
  static const String defaultSupabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://ngvsjbjwtcoudaesfsgo.supabase.co',
  );
  static const String defaultAnonKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );
}
