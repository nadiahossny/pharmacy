import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../data/ledger.dart';

/// دخول سريع برمز 4 أرقام / تبديل المستخدم.
/// Lists the people remembered on this device (تذكر هذا الجهاز). Tap a
/// name, type the 4-digit PIN, and the app opens in about a second.
class QuickUnlockPanel extends StatefulWidget {
  const QuickUnlockPanel({super.key});
  @override
  State<QuickUnlockPanel> createState() => _QuickUnlockPanelState();
}

class _QuickUnlockPanelState extends State<QuickUnlockPanel> {
  List<Json>? profiles;
  String? selected;
  String pin = '';
  String? error;
  bool busy = false;
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final list = await context.read<SessionController>().savedProfiles();
    if (!mounted) return;
    setState(() {
      profiles = list
          .where((p) => (p['pin_hash'] as String? ?? '').isNotEmpty)
          .toList();
      if (profiles!.length == 1) {
        selected = profiles!.first['user_id'] as String?;
      }
    });
    focus.requestFocus();
  }

  String _name(Json p) {
    final n = '${p['display_name'] ?? ''}'.trim();
    return n.isNotEmpty ? n : '${p['email'] ?? 'مستخدم'}';
  }

  String _role(Json p) => p['role'] == 'owner' ? 'المدير' : 'كاشير';

  Future<void> _digit(String d) async {
    if (busy || selected == null) return;
    setState(() {
      error = null;
      if (d == '<') {
        if (pin.isNotEmpty) pin = pin.substring(0, pin.length - 1);
      } else if (d == 'C') {
        pin = '';
        error = null;
      } else if (pin.length < 12) {
        pin += d;
      }
    });
    if (pin.length == 4) await _submit();
  }

  Future<void> _submit() async {
    final user = selected;
    if (user == null || pin.isEmpty) return;
    setState(() => busy = true);
    try {
      await context.read<SessionController>().quickUnlock(user, pin);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = userErrorText(e);
          pin = '';
        });
        await _load();
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = profiles;
    if (list == null || list.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return KeyboardListener(
      focusNode: focus,
      onKeyEvent: (e) {
        if (e is! KeyDownEvent) return;
        final ch = e.character;
        if (ch != null && RegExp(r'^[0-9٠-٩]$').hasMatch(ch)) {
          final code = ch.codeUnitAt(0);
          _digit(code >= 0x660 ? '${code - 0x660}' : ch);
        } else if (e.logicalKey == LogicalKeyboardKey.backspace) {
          _digit('<');
        } else if (e.logicalKey == LogicalKeyboardKey.enter) {
          _submit();
        }
      },
      child: Column(
        key: const ValueKey('quick-unlock-panel'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'دخول سريع برمز 4 أرقام',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const Text('اختار اسمك واكتب الرمز. الجهاز ده فاكرك.'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in list)
                ChoiceChip(
                  key: ValueKey('profile-${p['user_id']}'),
                  label: Text('${_name(p)} · ${_role(p)}'),
                  avatar: Icon(
                    p['role'] == 'owner'
                        ? Icons.admin_panel_settings_outlined
                        : Icons.point_of_sale_outlined,
                    size: 18,
                  ),
                  selected: selected == p['user_id'],
                  onSelected: (_) => setState(() {
                    selected = p['user_id'] as String?;
                    pin = '';
                    error = null;
                    focus.requestFocus();
                  }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (selected != null) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < 4; i++)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 8),
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < pin.length
                          ? const Color(0xFF0F2942)
                          : Colors.white,
                      border: Border.all(
                        color: const Color(0xFF0F2942),
                        width: 1.5,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Directionality(
              textDirection: TextDirection.ltr,
              child: GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 3,
                childAspectRatio: 2.4,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                children: [
                  for (final d in [
                    '1',
                    '2',
                    '3',
                    '4',
                    '5',
                    '6',
                    '7',
                    '8',
                    '9',
                    'C',
                    '0',
                    '<',
                  ])
                    OutlinedButton(
                      key: ValueKey('pin-$d'),
                      onPressed: busy ? null : () => _digit(d),
                      // The app-wide button padding plus the Cairo
                      // font's tall line height did not fit the grid
                      // cell, so the digits were cut in half.
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: d == '<'
                          ? const Icon(Icons.backspace_outlined)
                          : d == 'C'
                          ? const Tooltip(
                              message: 'مسح الرمز كله',
                              child: Text(
                                'مسح',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            )
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                d,
                                style: const TextStyle(
                                  fontSize: 22,
                                  height: 1.2,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                    ),
                ],
              ),
            ),
          ],
          if (busy)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                error!,
                style: const TextStyle(
                  color: Color(0xFF7F1D1D),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          const SizedBox(height: 16),
          const Divider(),
          const Text(
            'أول مرة على الجهاز ده، أو إعدادات حساسة؟ سجّل الدخول بالإيميل وكلمة السر تحت.',
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
