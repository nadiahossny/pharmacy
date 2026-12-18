import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/session_controller.dart';

/// Shown on top of every page while the owner's cloud session on this device
/// still needs the Authenticator code. Verifying once keeps this device
/// trusted (the verified session is what quick unlock resumes).
class OwnerMfaBanner extends StatelessWidget {
  const OwnerMfaBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    if (!session.mfaRequired || !session.isOwner || session.demo) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('owner-mfa-banner'),
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(Icons.shield_outlined, color: colors.onErrorContainer),
            Text(
              'المزامنة واقفة: حساب المدير محتاج تأكيد مرة واحدة على الجهاز ده.',
              style: TextStyle(
                color: colors.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
            FilledButton.icon(
              key: const ValueKey('owner-mfa-open'),
              onPressed: () => showOwnerMfaDialog(context),
              icon: const Icon(Icons.verified_user_outlined),
              label: const Text('تأكيد حساب المدير'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks for the 6-digit Authenticator code. When the owner account has no
/// Authenticator yet, it first shows the setup key to add in the app.
/// Returns true when the device was verified.
Future<bool> showOwnerMfaDialog(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _OwnerMfaDialog(),
  );
  return result == true;
}

class _OwnerMfaDialog extends StatefulWidget {
  const _OwnerMfaDialog();

  @override
  State<_OwnerMfaDialog> createState() => _OwnerMfaDialogState();
}

class _OwnerMfaDialogState extends State<_OwnerMfaDialog> {
  final _code = TextEditingController();
  bool _preparing = true, _saving = false, _enrolling = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      final enrolling = await context
          .read<SessionController>()
          .prepareOwnerMfa();
      if (!mounted) return;
      setState(() => _enrolling = enrolling);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = userErrorText(e));
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _verify() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await context.read<SessionController>().verifyOwnerMfa(_code.text);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = userErrorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    final theme = Theme.of(context);
    final secret = session.enrollmentSecret;
    return AlertDialog(
      title: const Text('تأكيد حساب المدير'),
      content: SizedBox(
        width: 440,
        child: _preparing
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Text(
                      _enrolling
                          ? 'أول مرة بس: افتح تطبيق المصادقة على الموبايل (Google Authenticator أو Microsoft Authenticator)، اختار «إضافة حساب» ثم «إدخال مفتاح يدوي» وحط المفتاح ده:'
                          : 'افتح تطبيق المصادقة على الموبايل واكتب الكود المكوّن من ٦ أرقام اللي ظاهر لحساب الصيدلية. ده بيتطلب مرة واحدة بس على كل جهاز.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    if (_enrolling && secret != null)
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SelectableText(
                              secret,
                              key: const ValueKey('owner-mfa-secret'),
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                letterSpacing: 1.2,
                                color: theme.colorScheme.onSecondaryContainer,
                              ),
                            ),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: TextButton.icon(
                                onPressed: () => Clipboard.setData(
                                  ClipboardData(text: secret),
                                ),
                                icon: const Icon(Icons.copy, size: 16),
                                label: const Text('نسخ المفتاح'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (_enrolling)
                      Text(
                        'وبعدها اكتب الكود اللي هيظهر في التطبيق:',
                        style: theme.textTheme.bodyMedium,
                      ),
                    TextField(
                      key: const ValueKey('owner-mfa-code'),
                      controller: _code,
                      autofocus: true,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: const TextStyle(
                        fontSize: 22,
                        letterSpacing: 6,
                        fontWeight: FontWeight.w700,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'الكود (٦ أرقام)',
                        border: OutlineInputBorder(),
                        counterText: '',
                      ),
                      onSubmitted: (_) => _verify(),
                    ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('بعدين'),
        ),
        FilledButton(
          key: const ValueKey('owner-mfa-verify'),
          onPressed: _preparing || _saving ? null : _verify,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('تأكيد'),
        ),
      ],
    );
  }
}
