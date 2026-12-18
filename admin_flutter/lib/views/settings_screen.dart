import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../providers/app_provider.dart';
import 'staff_management_section.dart';
import '../widgets/app_layout.dart';
import '../widgets/counter_controls.dart';
import '../widgets/pharma_sys_logo.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _urlController,
      _anonKeyController,
      _nameController,
      _phoneController,
      _addressController,
      _currencyController;
  bool _isTesting = false, _configurationSaved = false;
  bool _syncedLoaded = false, _profileEdited = false;
  String? _testResult;
  bool get ar => context.read<AppProvider>().isArabic;
  String t(String arabic, String english) => ar ? arabic : english;
  @override
  void initState() {
    super.initState();
    final app = context.read<AppProvider>();
    _urlController = TextEditingController(text: app.supabaseUrl);
    _anonKeyController = TextEditingController(text: app.supabaseAnonKey);
    _nameController = TextEditingController(text: app.pharmacyName);
    _phoneController = TextEditingController(text: app.pharmacyPhone);
    _addressController = TextEditingController(text: app.pharmacyAddress);
    _currencyController = TextEditingController(text: app.currency);
    _syncedLoaded = app.isLoaded;
  }

  void _syncFromApp(AppProvider app) {
    if (!app.isLoaded || _syncedLoaded) return;
    _syncedLoaded = true;
    _urlController.text = app.supabaseUrl;
    _anonKeyController.text = app.supabaseAnonKey;
    if (!_profileEdited) {
      _nameController.text = app.pharmacyName;
      _phoneController.text = app.pharmacyPhone;
      _addressController.text = app.pharmacyAddress;
      _currencyController.text = app.currency;
    }
  }

  @override
  void dispose() {
    for (final c in [
      _urlController,
      _anonKeyController,
      _nameController,
      _phoneController,
      _addressController,
      _currencyController,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _testAndSaveConnection() async {
    setState(() {
      _isTesting = true;
      _testResult = null;
    });
    final app = context.read<AppProvider>();
    final success = await app.connectSupabase(
      url: _urlController.text.trim(),
      anonKey: _anonKeyController.text.trim(),
    );
    _urlController.text = app.supabaseUrl;
    if (!mounted) return;
    setState(() {
      _configurationSaved = success;
      _isTesting = false;
      _testResult = success
          ? t(
              'تم حفظ إعداد الاتصال. سجل الدخول للتحقق من الصلاحيات والمزامنة.',
              'Connection settings saved. Sign in to verify permissions and synchronize.',
            )
          : t(
              'تعذر إعداد الاتصال. استخدم رابط HTTPS ومفتاح Publishable فقط؛ أعد تشغيل التطبيق لتغيير المشروع.',
              'Could not configure the connection. Use HTTPS and a publishable key; restart the app to change projects.',
            );
    });
  }

  Future<void> _savePharmacyProfile() async {
    _profileEdited = true;
    await context.read<AppProvider>().updatePharmacyProfile(
      name: _nameController.text.trim(),
      phone: _phoneController.text.trim(),
      address: _addressController.text.trim(),
      currency: _currencyController.text.trim(),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          t('تم حفظ بيانات الصيدلية بنجاح', 'Pharmacy details saved'),
        ),
      ),
    );
  }

  void _onProfileChanged(String _) {
    _profileEdited = true;
    context.read<AppProvider>().updatePharmacyProfile(
      name: _nameController.text.trim(),
      phone: _phoneController.text.trim(),
      address: _addressController.text.trim(),
      currency: _currencyController.text.trim(),
    );
  }

  Widget field(
    TextEditingController controller,
    String label,
    IconData icon, {
    bool ltr = false,
    bool readOnly = false,
    TextInputType? keyboard,
    ValueChanged<String>? onChanged,
  }) => TextField(
    controller: controller,
    readOnly: readOnly,
    keyboardType: keyboard,
    onChanged: onChanged,
    textDirection: ltr ? TextDirection.ltr : null,
    decoration: InputDecoration(labelText: label, prefixIcon: Icon(icon)),
  );
  Widget preference(String label, Widget control, {String? description}) =>
      LayoutBuilder(
        builder: (context, box) {
          final text = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (description != null) ...[
                const SizedBox(height: 4),
                Text(
                  description,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          );
          if (AppSpace.compact(context, box.maxWidth)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [text, const SizedBox(height: 12), control],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: text),
              const SizedBox(width: 24),
              control,
            ],
          );
        },
      );
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppProvider>(),
        session = context.watch<SessionController>(),
        colors = Theme.of(context).colorScheme;
    _syncFromApp(app);
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: EdgeInsets.all(box.maxWidth < 600 ? 16 : 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  child: PharmaSysBrandLockup(
                    logoSize: 46,
                    titleFontSize: 19,
                    subtitle: t(
                      'نظام إدارة الصيدلية ونقطة البيع · الإصدار ١.٠',
                      'Pharmacy & POS Management System · v1.0',
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                AppFormSection(
                  title: t(
                    'الاتصال الآمن بالصيدلية',
                    'Secure pharmacy connection',
                  ),
                  icon: Icons.cloud_sync_rounded,
                  description: t(
                    '١. احفظ رابط مشروع الصيدلية والمفتاح العام.\n٢. سجّل دخول بحسابك.\nربط الموقع الإلكتروني لسه مش متاح.',
                    'Save the pharmacy project URL and public key, then sign in. The customer website is deferred.',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      field(
                        _urlController,
                        t('رابط مشروع Supabase', 'Supabase project URL'),
                        Icons.link_rounded,
                        ltr: true,
                        keyboard: TextInputType.url,
                      ),
                      const SizedBox(height: 16),
                      field(
                        _anonKeyController,
                        t(
                          'مفتاح Publishable / Anon العام',
                          'Public publishable / anon key',
                        ),
                        Icons.key_rounded,
                        ltr: true,
                      ),
                      if (_testResult != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: _configurationSaved
                                ? colors.primaryContainer
                                : colors.errorContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                _configurationSaved
                                    ? Icons.check_circle_outline
                                    : Icons.error_outline,
                                color: _configurationSaved
                                    ? colors.onPrimaryContainer
                                    : colors.onErrorContainer,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  _testResult!,
                                  style: TextStyle(
                                    color: _configurationSaved
                                        ? colors.onPrimaryContainer
                                        : colors.onErrorContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      AppActionGroup(
                        children: [
                          FilledButton.icon(
                            key: const ValueKey('save-connection'),
                            onPressed: _isTesting
                                ? null
                                : _testAndSaveConnection,
                            icon: _isTesting
                                ? SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colors.onSurfaceVariant,
                                    ),
                                  )
                                : const Icon(Icons.sync_rounded),
                            label: Text(
                              _isTesting
                                  ? t(
                                      'جاري فحص الاتصال...',
                                      'Checking connection…',
                                    )
                                  : t(
                                      'فحص الاتصال وحفظ الإعدادات',
                                      'Check connection and save',
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                AppFormSection(
                  title: t(
                    'بيانات الصيدلية وبون الفاتورة',
                    'Pharmacy and receipt details',
                  ),
                  icon: Icons.local_pharmacy_rounded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      field(
                        _nameController,
                        t('اسم الصيدلية', 'Pharmacy name'),
                        Icons.store_rounded,
                        onChanged: _onProfileChanged,
                      ),
                      const SizedBox(height: 16),
                      AppFieldPair(
                        firstFlex: 2,
                        first: field(
                          _phoneController,
                          t('رقم الهاتف والواتساب', 'Phone and WhatsApp'),
                          Icons.phone_rounded,
                          ltr: true,
                          keyboard: TextInputType.phone,
                          onChanged: _onProfileChanged,
                        ),
                        second: field(
                          _currencyController,
                          t('العملة', 'Currency'),
                          Icons.payments_outlined,
                          ltr: true,
                          readOnly: true,
                        ),
                      ),
                      const SizedBox(height: 16),
                      field(
                        _addressController,
                        t(
                          'عنوان الصيدلية على البون',
                          'Pharmacy address on receipt',
                        ),
                        Icons.location_on_rounded,
                        onChanged: _onProfileChanged,
                      ),
                      const SizedBox(height: 24),
                      AppActionGroup(
                        children: [
                          FilledButton.icon(
                            key: const ValueKey('save-profile'),
                            onPressed: _savePharmacyProfile,
                            icon: const Icon(Icons.save_outlined),
                            label: Text(
                              t('حفظ بيانات الصيدلية', 'Save pharmacy details'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                AppFormSection(
                  title: t('المظهر واللغة', 'Appearance and language'),
                  icon: Icons.tune_rounded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      preference(
                        t('طباعة بون الفاتورة تلقائياً', 'Print receipts automatically'),
                        Switch(
                          value: app.printReceiptsEnabled,
                          onChanged: (v) => app.setPrintReceiptsEnabled(v),
                        ),
                      ),
                      const Divider(),
                      preference(
                        t('عرض بون الطباعة', 'Receipt paper width'),
                        DropdownButton<double>(
                          value: app.receiptWidth,
                          items: const [
                            DropdownMenuItem(value: 58, child: Text('58 mm')),
                            DropdownMenuItem(value: 80, child: Text('80 mm')),
                          ],
                          onChanged: (v) {
                            if (v != null) app.setReceiptWidth(v);
                          },
                        ),
                      ),

                    ],
                  ),
                ),
                // وضع التجربة: developer-only, hidden from the release build.
                if (kDebugMode) ...[
                  const SizedBox(height: 24),
                  const SandboxModeCard(),
                ],
                if (session.repository != null && session.isOwner) ...[
                  const SizedBox(height: 24),
                  const ReauthGate(child: StaffManagementSection()),
                ],
                if ((session.repository != null && session.isOwner) ||
                    session.handoverCode != null) ...[
                  const SizedBox(height: 24),
                  const CounterControls(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}


/// Sensitive admin settings (staff, roles, devices) need the full password
/// again, even when the app was opened with the 4-digit quick PIN.
class ReauthGate extends StatefulWidget {
  final Widget child;
  const ReauthGate({super.key, required this.child});
  @override
  State<ReauthGate> createState() => _ReauthGateState();
}

class _ReauthGateState extends State<ReauthGate> {
  bool unlocked = false, busy = false;
  String? error;
  final password = TextEditingController();

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    if (unlocked || session.demo) return widget.child;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'إدارة الموظفين والصلاحيات',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
            ),
            const Text(
              'إعدادات حساسة: اكتب كلمة السر بتاعة حسابك (مش رمز الـ 4 أرقام) عشان تفتحها.',
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('reauth-password'),
              controller: password,
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'كلمة السر',
                errorText: error,
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await session.reauthenticate(password.text);
                        if (mounted) setState(() => unlocked = true);
                      } catch (_) {
                        if (mounted) {
                          setState(() => error = 'كلمة السر غلط أو مفيش إنترنت.');
                        }
                      } finally {
                        password.clear();
                        if (mounted) setState(() => busy = false);
                      }
                    },
              child: const Text('فتح الإعدادات الحساسة'),
            ),
          ],
        ),
      ),
    );
  }
}


/// وضع التجربة / بيانات اختبار شاملة — test every scenario before loading
/// the real pharmacy data. The sandbox is a separate local database that
/// never syncs to the cloud.
class SandboxModeCard extends StatefulWidget {
  const SandboxModeCard({super.key});
  @override
  State<SandboxModeCard> createState() => _SandboxModeCardState();
}

class _SandboxModeCardState extends State<SandboxModeCard> {
  bool busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(userErrorText(e))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    return Card(
      key: const ValueKey('sandbox-mode-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const ValueKey('sandbox-toggle'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'وضع التجربة / بيانات اختبار شاملة',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
              ),
              subtitle: const Text(
                'قاعدة بيانات تجريبية منفصلة على الجهاز ده بس، ومش بتتبعت للسحابة. '
                'فيها: صنف عادي، بيع شريط من علبة، رصيد صفر، رصيد قليل، صنف منتهي، '
                'صنف قرب ينتهي، صنف من غير تاريخ صلاحية، صنف من غير تكلفة، بدائل بنفس '
                'المادة الفعالة، باركود للتجربة، وفاتورة شراء.',
              ),
              value: session.demo,
              onChanged: busy
                  ? null
                  : (on) => _run(() async {
                      if (on) {
                        await session.lock();
                        await session.openDemo();
                      } else {
                        await session.leaveDemo();
                      }
                    }),
            ),
            if (session.demo && session.repository != null) ...[
              const SizedBox(height: 8),
              const Text(
                'باركود التجربة: 6221025000017 (بنادول اكسترا) — اكتبه في خانة البحث في الكاشير واضغط Enter.',
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('sandbox-reset'),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF7F1D1D),
                  foregroundColor: Colors.white,
                ),
                onPressed: busy
                    ? null
                    : () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('مسح بيانات التجربة؟'),
                            content: const Text(
                              'هيتمسح كل اللي اتعمل في وضع التجربة (أصناف ومبيعات تجريبية). '
                              'بيانات الصيدلية الفعلية مش هتتأثر. بعدها سجّل الدخول بحسابك.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('رجوع'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('امسح وابدأ'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) await _run(session.resetSandbox);
                      },
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text(
                  'مسح بيانات التجربة والبدء ببيانات الصيدلية الفعلية',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
