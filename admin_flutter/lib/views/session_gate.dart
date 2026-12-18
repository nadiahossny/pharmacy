import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/session_controller.dart';
import '../providers/app_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/local_reports.dart';
import '../providers/orders_provider.dart';
import '../providers/pos_provider.dart';
import '../widgets/pharma_sys_logo.dart';
import '../widgets/quick_unlock_panel.dart';
import 'settings_screen.dart';

class SessionGate extends StatefulWidget {
  final Widget child;
  const SessionGate({super.key, required this.child});
  @override
  State<SessionGate> createState() => _SessionGateState();
}

/// The name shown in the top bar: the display name, or the part of the
/// email before @, kept short so the bar never overflows.
String _identity(String name, String role) {
  final base = name.contains('@') ? name.split('@').first : name.trim();
  if (base.isEmpty) return role;
  final short = base.length > 18 ? '${base.substring(0, 17)}…' : base;
  return '$short · $role';
}

class _SessionGateState extends State<SessionGate> {
  final email = TextEditingController();
  final password = TextEditingController();
  final pin = TextEditingController();
  final otp = TextEditingController();
  bool busy = false;
  bool obscurePassword = true;
  bool obscurePin = true;
  String? error;

  Future<void> run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = userErrorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    pin.dispose();
    otp.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    final app = context.watch<AppProvider>();
    final ar = app.isArabic;
    final theme = Theme.of(context);

    if (session.repository != null) {
      LocalReports.of(session.repository!);
      final syncTime = session.repository!.lastSync != null
          ? session.repository!.lastSync!.toLocal().toString().substring(0, 16)
          : '—';
      final media = MediaQuery.of(context);
      // On phones the strip is one short line: icon, short status, role, and
      // the two actions. The full sentence stays as a tooltip.
      final phone = media.size.width < 600 || media.size.height < 520;
      return MultiProvider(
        key: ValueKey(session.repository),
        providers: [
          ChangeNotifierProvider(create: (_) => OrdersProvider()),
          ChangeNotifierProvider(create: (_) => InventoryProvider()),
          ChangeNotifierProvider(create: (_) => PosProvider()),
        ],
        child: Column(
          children: [
            Material(
              color: session.demo
                  ? Colors.amber.shade100
                  : (session.online
                        ? theme.colorScheme.surfaceContainerLow
                        : Colors.orange.shade100),
              shape: session.demo || !session.online
                  ? null
                  : Border(
                      bottom: BorderSide(
                        color: theme.colorScheme.outlineVariant,
                      ),
                    ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: phone ? 8 : 16,
                    vertical: phone ? 0 : 6,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        session.demo
                            ? Icons.science_outlined
                            : (session.online
                                  ? Icons.cloud_done_outlined
                                  : Icons.cloud_off),
                        size: 18,
                        color: session.demo
                            ? Colors.amber.shade900
                            : (session.online
                                  ? theme.colorScheme.primary
                                  : Colors.deepOrange.shade800),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          session.demo
                              ? (ar
                                    ? 'وضع تجريبي — البيانات غير حقيقية ولن تؤثر على الصيدلية'
                                    : 'Demo mode — fictional data, production is safe')
                              : session.syncIssue != null
                              ? (ar
                                    ? 'متصل، بس السيرفر رفض حركة: ${session.syncIssue}'
                                    : 'Connected, but the server refused a change: ${session.syncIssue}')
                              : phone
                              ? (session.online
                                    ? (ar
                                          ? 'متصل · ${syncTime.length > 11 ? syncTime.substring(11) : syncTime}'
                                          : 'Online · ${syncTime.length > 11 ? syncTime.substring(11) : syncTime}')
                                    : (ar
                                          ? 'بدون إنترنت · محفوظ على الجهاز'
                                          : 'Offline · saved on device'))
                              : (session.online
                                    ? (ar
                                          ? 'متصل بالسحابة · آخر مزامنة: $syncTime'
                                          : 'Connected to cloud · Last sync: $syncTime')
                                    : (ar
                                          ? 'يعمل محلياً على الجهاز · الحركات محفوظة وستُرفع تلقائياً عند عودة الإنترنت'
                                          : 'Working locally on device · Changes saved and will sync automatically')),
                          maxLines: phone ? 1 : null,
                          overflow: phone ? TextOverflow.ellipsis : null,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: session.demo
                                ? Colors.amber.shade900
                                : (session.online
                                      ? theme.colorScheme.onSurfaceVariant
                                      : Colors.deepOrange.shade900),
                          ),
                        ),
                      ),
                      if (!session.demo) ...[
                        if (!phone)
                          Container(
                            margin: const EdgeInsetsDirectional.only(end: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: session.repository!.counter
                                  ? theme.colorScheme.secondaryContainer
                                  : theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              session.repository!.counter
                                  ? (ar ? 'جهاز كاشير' : 'Counter')
                                  : (ar ? 'مراجعة بس' : 'Review only'),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: session.repository!.counter
                                    ? theme.colorScheme.onSecondaryContainer
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        Container(
                          margin: const EdgeInsetsDirectional.only(end: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: session.isOwner
                                ? theme.colorScheme.primaryContainer
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Tooltip(
                            message: ar
                                ? 'الصلاحية جاية من حسابك على السيرفر (جدول أعضاء الصيدلية)، والمدير بس هو اللي يغيّرها من «إدارة فريق الصيدلية».'
                                : 'Your role comes from your pharmacy membership on the server. Only a manager can change it.',
                            child: Text(
                              key: const ValueKey('signed-in-identity'),
                              _identity(
                                session.displayName,
                                session.isOwner
                                    ? (ar ? 'المدير' : 'Manager')
                                    : (ar ? 'كاشير' : 'Staff'),
                              ),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: session.isOwner
                                    ? theme.colorScheme.onPrimaryContainer
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          visualDensity: phone ? VisualDensity.compact : null,
                          tooltip: ar ? 'مزامنة الحركات مع السحابة الآن' : 'Sync now',
                          onPressed: session.syncing ? null : session.sync,
                          icon: session.syncing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.sync),
                        ),
                      ],
                      IconButton(
                        visualDensity: phone ? VisualDensity.compact : null,
                        tooltip: 'قفل الشاشة السريع (PIN) / تبديل المستخدم',
                        onPressed: session.lock,
                        icon: const Icon(Icons.lock_person_outlined),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(child: widget.child),
          ],
        ),
      );
    }

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: theme.brightness == Brightness.dark
                ? [AppColors.bgDark, const Color(0xFF1A2730)]
                : [AppColors.bgLight, const Color(0xFFE4EEF5)],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [],
                ),
              ),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Container(
                        key: const ValueKey('sign-in-panel'),
                        padding: const EdgeInsets.all(32),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: theme.colorScheme.outlineVariant,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: theme.brightness == Brightness.dark
                                    ? 0.28
                                    : 0.07,
                              ),
                              blurRadius: 32,
                              offset: const Offset(0, 12),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PharmaSysBrandLockup(
                              logoSize: 52,
                              titleFontSize: 22,
                              subtitle: ar
                                  ? 'إدارة الصيدلية ونقطة البيع'
                                  : 'Pharmacy & POS Management',
                            ),
                            const SizedBox(height: 16),
                            const QuickUnlockPanel(),
                            const SizedBox(height: 12),
                            Text(
                              ar
                                  ? 'أهلاً بك! اكتب البريد وكلمة المرور للمتابعة'
                                  : 'Welcome back! Sign in to continue',
                              style: TextStyle(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(height: 24),
                            TextField(
                              controller: email,
                              textDirection: TextDirection.ltr,
                              keyboardType: TextInputType.emailAddress,
                              decoration: InputDecoration(
                                labelText: ar ? 'البريد الإلكتروني' : 'Email',
                                prefixIcon: const Icon(Icons.email_outlined),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 16),
                            TextField(
                              controller: password,
                              obscureText: obscurePassword,
                              textDirection: TextDirection.ltr,
                              decoration: InputDecoration(
                                labelText: ar ? 'كلمة المرور' : 'Password',
                                prefixIcon: const Icon(Icons.lock_outline),
                                suffixIcon: IconButton(
                                  tooltip: obscurePassword
                                      ? (ar
                                            ? 'إظهار كلمة المرور'
                                            : 'Show password')
                                      : (ar
                                            ? 'إخفاء كلمة المرور'
                                            : 'Hide password'),
                                  onPressed: () => setState(
                                    () => obscurePassword = !obscurePassword,
                                  ),
                                  icon: Icon(
                                    obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                                border: const OutlineInputBorder(),
                              ),
                              onSubmitted: (_) {
                                if (!busy) {
                                  run(
                                    () => session.login(
                                      email.text.trim(),
                                      password.text,
                                      pin.text.trim(),
                                      otp.text.trim(),
                                    ),
                                  );
                                }
                              },
                            ),
                            const SizedBox(height: 16),
                            TextField(
                              controller: pin,
                              obscureText: obscurePin,
                              textDirection: TextDirection.ltr,
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                labelText: 'رمز دخول سريع (4 أرقام)',
                                helperText:
                                    'تذكر هذا الجهاز: بعد كده تدخل بالرمز ده بس في ثانية، حتى بدون إنترنت لمدة 24 ساعة.',
                                prefixIcon: const Icon(Icons.pin_outlined),
                                suffixIcon: IconButton(
                                  tooltip: obscurePin
                                      ? (ar ? 'إظهار الرمز' : 'Show PIN')
                                      : (ar ? 'إخفاء الرمز' : 'Hide PIN'),
                                  onPressed: () =>
                                      setState(() => obscurePin = !obscurePin),
                                  icon: Icon(
                                    obscurePin
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                            if (session.mfaRequired ||
                                session.enrollmentSecret != null ||
                                otp.text.isNotEmpty) ...[
                              if (session.enrollmentSecret != null) ...[
                                const SizedBox(height: 16),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.secondaryContainer,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        ar
                                            ? 'أضف مفتاح المصادقة التالي إلى تطبيق Authenticator ثم أدخل الرمز المكون من 6 أرقام:'
                                            : 'Add this TOTP setup secret to your Authenticator app, then enter the 6-digit code:',
                                        style: TextStyle(
                                          color: theme
                                              .colorScheme
                                              .onSecondaryContainer,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      SelectableText(
                                        session.enrollmentSecret!,
                                        textDirection: TextDirection.ltr,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: theme
                                              .colorScheme
                                              .onSecondaryContainer,
                                        ),
                                      ),
                                      Align(
                                        alignment:
                                            AlignmentDirectional.centerEnd,
                                        child: TextButton.icon(
                                          onPressed: () => Clipboard.setData(
                                            ClipboardData(
                                              text: session.enrollmentSecret!,
                                            ),
                                          ),
                                          icon: const Icon(
                                            Icons.copy,
                                            size: 16,
                                          ),
                                          label: Text(
                                            ar ? 'نسخ المفتاح' : 'Copy secret',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              const SizedBox(height: 16),
                              TextField(
                                controller: otp,
                                textDirection: TextDirection.ltr,
                                keyboardType: TextInputType.number,
                                decoration: InputDecoration(
                                  labelText: ar
                                      ? 'رمز تطبيق المصادقة (6 أرقام)'
                                      : 'Authenticator Code (6 digits)',
                                  prefixIcon: const Icon(
                                    Icons.security_outlined,
                                  ),
                                  border: const OutlineInputBorder(),
                                ),
                                onSubmitted: (_) {
                                  if (!busy) {
                                    run(
                                      () => session.login(
                                        email.text.trim(),
                                        password.text,
                                        pin.text.trim(),
                                        otp.text.trim(),
                                      ),
                                    );
                                  }
                                },
                              ),
                            ],
                            if (session.handoverCode != null) ...[
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      ar
                                          ? 'تم قفل الكاشير على الجهاز ده ومكانه فضي. أي جهاز تاني يقدر يتفعّل كاشير من غير كود.'
                                          : 'The counter is closed on this device and its slot is free. Another device can become a counter without a code.',
                                      style: TextStyle(
                                        color: theme
                                            .colorScheme
                                            .onPrimaryContainer,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            if (error != null) ...[
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.errorContainer,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.error_outline,
                                      color: theme.colorScheme.onErrorContainer,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        error!,
                                        style: TextStyle(
                                          color: theme
                                              .colorScheme
                                              .onErrorContainer,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 24),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: busy
                                  ? null
                                  : () => run(
                                      () => session.login(
                                        email.text.trim(),
                                        password.text,
                                        pin.text.trim(),
                                        otp.text.trim(),
                                      ),
                                    ),
                              icon: busy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.login),
                              label: Text(
                                ar ? 'تسجيل الدخول' : 'Sign in',
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: busy
                                  ? null
                                  : () => run(
                                      () => session.unlock(pin.text.trim()),
                                    ),
                              icon: const Icon(Icons.offline_bolt_outlined),
                              label: const Text('دخول بالرمز بدون إنترنت'),
                            ),
                            const SizedBox(height: 16),
                            const Divider(),
                            const SizedBox(height: 8),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                // وضع التجربة: developer-only, hidden in release.
                                if (kDebugMode)
                                  TextButton.icon(
                                    onPressed: busy
                                        ? null
                                        : () => run(session.openDemo),
                                    icon: const Icon(
                                      Icons.play_circle_outline,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'وضع التجربة (بيانات اختبار شاملة)',
                                    ),
                                  ),
                                TextButton.icon(
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => Scaffold(
                                        appBar: AppBar(
                                          title: Text(
                                            ar ? 'الإعدادات' : 'Configuration',
                                          ),
                                        ),
                                        body: const SettingsScreen(),
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(
                                    Icons.settings_outlined,
                                    size: 18,
                                  ),
                                  label: Text(
                                    ar ? 'إعداد السحابة' : 'Cloud Setup',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
