import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/session_controller.dart';
import '../core/supabase_service.dart';
import '../providers/app_provider.dart';
import '../widgets/app_layout.dart';
import '../widgets/owner_mfa_dialog.dart';

class StaffManagementSection extends StatefulWidget {
  const StaffManagementSection({super.key});

  @override
  State<StaffManagementSection> createState() => _StaffManagementSectionState();
}

class _StaffManagementSectionState extends State<StaffManagementSection> {
  List<Map<String, dynamic>> _members = [];
  bool _loading = false;
  String? _error;
  bool _needsMfa = false;

  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final session = context.read<SessionController>();
    if (!session.isOwner || session.demo || !session.online) return;
    setState(() {
      _loading = true;
      _error = null;
      _needsMfa = false;
    });
    try {
      final rows = await SupabaseService.instance.listMembers();
      if (!mounted) return;
      setState(() => _members = rows);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = userErrorText(e);
        _needsMfa = isOwnerMfaError(e);
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showMemberDialog({Map<String, dynamic>? existing}) async {
    final emailCtrl = TextEditingController(
      text: existing?['email'] as String? ?? '',
    );
    final nameCtrl = TextEditingController(
      text: existing?['display_name'] as String? ?? '',
    );
    var role = existing?['role'] as String? ?? 'staff';
    var active = existing?['active'] as bool? ?? true;
    String? dialogError;
    final ar = context.read<AppProvider>().isArabic;
    String tr(String a, String e) => ar ? a : e;
    var saving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(
            existing == null
                ? tr('إضافة موظف / صلاحية', 'Add Staff / Role')
                : tr('تعديل صلاحية الموظف', 'Edit Staff Member'),
          ),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    tr(
                      'الصلاحية بيحددها المدير بس من هنا، والموظف مش بيختارها بنفسه. اعمل له حساب بإيميل وكلمة سر الأول في Supabase Authentication، وبعدها اكتب الإيميل هنا واختار صلاحيته.',
                      'Create the email/password account in Supabase Authentication first, then assign their role here.',
                    ),
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: emailCtrl,
                    readOnly: existing != null,
                    textDirection: TextDirection.ltr,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: tr('البريد الإلكتروني', 'Email Address'),
                      prefixIcon: const Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: tr('الاسم المعروض', 'Display Name'),
                      prefixIcon: const Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: role,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: tr('الصلاحية', 'Role'),
                      prefixIcon: const Icon(Icons.verified_user_outlined),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'staff',
                        child: Text(
                          tr(
                            'كاشير / موظف (بيع ومرتجع وبحث ونواقص فقط)',
                            'كاشير / موظف (البيع، المرتجعات، البحث والنواقص)',
                          ),
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'owner',
                        child: Text(
                          tr(
                            'مدير الصيدلية (صلاحية كاملة)',
                            'Manager (Full access)',
                          ),
                        ),
                      ),
                    ],
                    onChanged: (v) => setDialog(() => role = v ?? 'staff'),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('الحساب نشط', 'Account Active')),
                    value: active,
                    onChanged: (v) => setDialog(() => active = v),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      dialogError!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx, false),
              child: Text(tr('إلغاء', 'Cancel')),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      setDialog(() {
                        saving = true;
                        dialogError = null;
                      });
                      try {
                        await SupabaseService.instance.upsertMember(
                          email: emailCtrl.text,
                          role: role,
                          active: active,
                          displayName: nameCtrl.text,
                        );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (!ctx.mounted) return;
                        setDialog(() {
                          saving = false;
                          dialogError = userErrorText(e);
                        });
                      }
                    },
              child: saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(tr('حفظ', 'Save')),
            ),
          ],
        ),
      ),
    );
    emailCtrl.dispose();
    nameCtrl.dispose();
    if (saved == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    if (!session.isOwner) return const SizedBox.shrink();

    final colors = Theme.of(context).colorScheme;
    return AppFormSection(
      title: t('إدارة فريق الصيدلية والصلاحيات', 'Staff & Role Access (RBAC)'),
      icon: Icons.admin_panel_settings_outlined,
      description: t(
        'المدير يرى التكلفة والأرباح والمشتريات والاستيراد. الكاشير مقيد بنقطة البيع والمرتجع والبحث وتسجيل النواقص.',
        'Managers access costs, profits, purchases, and imports. Staff/Cashiers are restricted to POS, returns, lookup, and shortage logging.',
      ),
      child: session.demo || !session.online
          ? Text(
              t(
                'سجّل الدخول أونلاين بحساب مدير الصيدلية لإدارة حسابات الموظفين.',
                'Sign in online as Manager to manage staff accounts.',
              ),
              style: TextStyle(color: colors.onSurfaceVariant),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _loading ? null : () => _showMemberDialog(),
                      icon: const Icon(Icons.person_add_outlined),
                      label: Text(t('إضافة / ربط موظف', 'Add / Link Staff')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _loading ? null : _load,
                      icon: const Icon(Icons.refresh),
                      label: Text(t('تحديث القائمة', 'Refresh')),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_loading) const LinearProgressIndicator(),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                if (_needsMfa)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton.icon(
                        key: const ValueKey('staff-owner-mfa'),
                        onPressed: () async {
                          if (await showOwnerMfaDialog(context) && mounted) {
                            await _load();
                          }
                        },
                        icon: const Icon(Icons.verified_user_outlined),
                        label: const Text('تأكيد حساب المدير بكود المصادقة'),
                      ),
                    ),
                  ),
                for (final m in _members) ...[
                  const Divider(height: 16),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      backgroundColor: m['role'] == 'owner'
                          ? colors.primaryContainer
                          : colors.surfaceContainerHighest,
                      child: Icon(
                        m['role'] == 'owner'
                            ? Icons.shield_outlined
                            : Icons.point_of_sale_outlined,
                        color: m['role'] == 'owner'
                            ? colors.onPrimaryContainer
                            : colors.onSurfaceVariant,
                      ),
                    ),
                    title: Text(
                      '${(m['display_name'] as String?)?.isNotEmpty == true ? m['display_name'] : m['email']}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${m['email']} · ${m['role'] == 'owner' ? t('مدير الصيدلية', 'Manager') : t('كاشير / موظف', 'Staff / Cashier')}',
                    ),
                    trailing: Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Chip(
                          label: Text(
                            m['active'] == true
                                ? t('نشط', 'Active')
                                : t('موقوف', 'Disabled'),
                          ),
                          backgroundColor: m['active'] == true
                              ? AppColors.statusPalette(
                                  AppColors.statusDelivered,
                                  Theme.of(context).brightness,
                                ).background
                              : AppColors.statusPalette(
                                  AppColors.statusCancelled,
                                  Theme.of(context).brightness,
                                ).background,
                        ),
                        IconButton(
                          tooltip: t('تعديل', 'Edit'),
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _showMemberDialog(existing: m),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}
