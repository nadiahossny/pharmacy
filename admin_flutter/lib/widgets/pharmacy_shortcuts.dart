import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../providers/inventory_provider.dart';
import '../providers/pos_provider.dart';
import '../views/product_movement_screen.dart';
import '../views/purchase_invoice_screen.dart';
import '../views/supplier_offers/offers_comparator_screen.dart';

const pharmacyShortcutHelp =
    'Ctrl+B  فاتورة مشتريات\nCtrl+S  شاشة البيع والكاشير\nCtrl+F  البحث (في الشاشة الحالية أو الكاشير)\nCtrl+F3  النواقص\nCtrl+Shift+O  مقارنة عروض الموردين\nCtrl+I  الأدوية والمخزن\nCtrl+M  التقارير وسجل المبيعات\nCtrl+H  حركة الصنف\nF4  خصم الصنف\nShift+F4  خصم الفاتورة\nCtrl+Enter  مراجعة البيع\n↑ ↓ Enter  اختيار نتيجة\nEsc  قفل النافذة بدون مسح الفاتورة';

Future<void> openPharmacyPage(
  BuildContext context,
  Widget child, {
  required String title,
  ValueChanged<int>? navigate,
}) async {
  final delegate =
      navigate ??
      context.findAncestorWidgetOfExactType<PharmacyShortcuts>()?.navigate;
  final pos = context.read<PosProvider>();
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (route) => ChangeNotifierProvider.value(
        value: pos,
        child: PharmacyShortcuts(
          navigate: (page) {
            Navigator.pop(route);
            delegate?.call(page);
          },
          child: Scaffold(
            appBar: AppBar(title: Text(title)),
            body: child,
          ),
        ),
      ),
    ),
  );
}

class ShortcutHelpButton extends StatelessWidget {
  const ShortcutHelpButton({super.key});
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'اختصارات الكيبورد',
    icon: const Icon(Icons.keyboard_outlined),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اختصارات الكيبورد'),
        content: const SingleChildScrollView(
          child: SelectableText(pharmacyShortcutHelp),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    ),
  );
}

class PharmacyShortcuts extends StatefulWidget {
  final Widget child;
  final ValueChanged<int> navigate;
  final bool listenGlobally;
  final int? currentIndex;
  const PharmacyShortcuts({
    super.key,
    required this.child,
    required this.navigate,
    this.listenGlobally = false,
    this.currentIndex,
  });

  @override
  State<PharmacyShortcuts> createState() => _PharmacyShortcutsState();
}

class _PharmacyShortcutsState extends State<PharmacyShortcuts> {
  bool _shortcutPageOpen = false;
  @override
  void initState() {
    super.initState();
    if (widget.listenGlobally) HardwareKeyboard.instance.addHandler(_globalKey);
  }

  @override
  void dispose() {
    if (widget.listenGlobally) {
      HardwareKeyboard.instance.removeHandler(_globalKey);
    }
    super.dispose();
  }

  bool _globalKey(KeyEvent event) {
    if (event is! KeyDownEvent || !HardwareKeyboard.instance.isControlPressed) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyO &&
        HardwareKeyboard.instance.isShiftPressed) {
      _openOffersComparator();
      return true;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.keyS:
        _navigate(2);
        context.read<PosProvider>().focusSearch();
        return true;
      case LogicalKeyboardKey.keyF:
        _handleSearchShortcut();
        return true;
      case LogicalKeyboardKey.f3:
        _navigate(7);
        return true;
      case LogicalKeyboardKey.keyI:
        _navigate(3);
        return true;
      case LogicalKeyboardKey.keyM:
        _navigate(9);
        return true;
      case LogicalKeyboardKey.keyB:
        _openPurchaseInvoice();
        return true;
      case LogicalKeyboardKey.keyH:
        _openMovement();
        return true;
    }
    return false;
  }

  void _navigate(int page) {
    if (_shortcutPageOpen) Navigator.of(context).pop();
    widget.navigate(page);
  }

  void _handleSearchShortcut() {
    if (!_shortcutPageOpen &&
        (widget.currentIndex == 3 || widget.currentIndex == 8)) {
      try {
        context.read<InventoryProvider>().focusSearch();
        return;
      } catch (_) {}
    }
    _navigate(2);
    context.read<PosProvider>().focusSearch();
  }

  bool _isOwner() {
    try {
      return context.read<SessionController?>()?.isOwner ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _openPurchaseInvoice() async {
    if (_shortcutPageOpen || !_isOwner()) return;
    _shortcutPageOpen = true;
    try {
      await openPharmacyPage(
        context,
        const PurchaseInvoiceScreen(),
        title: 'فاتورة مشتريات (Ctrl+B)',
        navigate: widget.navigate,
      );
    } finally {
      if (mounted) _shortcutPageOpen = false;
    }
  }

  Future<void> _openMovement() async {
    if (_shortcutPageOpen) return;
    _shortcutPageOpen = true;
    try {
      await openPharmacyPage(
        context,
        ProductMovementScreen(
          productId: context.read<PosProvider>().selectedProductId,
        ),
        title: 'حركة الصنف',
        navigate: widget.navigate,
      );
    } finally {
      if (mounted) _shortcutPageOpen = false;
    }
  }

  Future<void> _openOffersComparator() async {
    if (_shortcutPageOpen) return;
    _shortcutPageOpen = true;
    try {
      await openPharmacyPage(
        context,
        const OffersComparatorScreen(),
        title: 'مقارنة عروض الموردين (Ctrl+Shift+O)',
        navigate: widget.navigate,
      );
    } finally {
      if (mounted) _shortcutPageOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      if (!widget.listenGlobally) ...{
        const SingleActivator(LogicalKeyboardKey.keyB, control: true):
            _openPurchaseInvoice,
        const SingleActivator(
          LogicalKeyboardKey.keyO,
          control: true,
          shift: true,
        ): _openOffersComparator,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          widget.navigate(2);
          context.read<PosProvider>().focusSearch();
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _handleSearchShortcut,
        const SingleActivator(LogicalKeyboardKey.f3, control: true): () =>
            widget.navigate(7),
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): () =>
            widget.navigate(3),
        const SingleActivator(LogicalKeyboardKey.keyM, control: true): () =>
            widget.navigate(9),
        const SingleActivator(LogicalKeyboardKey.keyH, control: true): () =>
            openPharmacyPage(
              context,
              ProductMovementScreen(
                productId: context.read<PosProvider>().selectedProductId,
              ),
              title: 'حركة الصنف',
              navigate: widget.navigate,
            ),
      },
    },
    child: Focus(autofocus: true, child: widget.child),
  );
}
