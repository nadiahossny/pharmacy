import '../widgets/pharmacy_shortcuts.dart';
import '../widgets/managed_dialog.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/session_controller.dart';
import '../core/supabase_service.dart';
import '../data/ledger.dart';
import '../data/sale_discount.dart';
import '../data/pharmacy_rules.dart';
import '../widgets/status_pill.dart';
import '../models/medicine_model.dart';
import '../providers/app_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/orders_provider.dart';
import '../providers/pos_provider.dart';
import '../widgets/app_layout.dart';
import '../widgets/missing_product_state.dart';
import '../widgets/product_picker_dialog.dart';
import '../widgets/substitute_dialog.dart';
import 'barcode_scanner_screen.dart';
import 'product_movement_screen.dart';

class PosScreen extends StatefulWidget {
  const PosScreen({super.key});
  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  final search = TextEditingController(), received = TextEditingController();
  final searchFocus = FocusNode(), resultsScroll = ScrollController();
  int highlighted = 0, cartIndex = -1, lastFocus = -1;

  /// Debounced copy of the search box (250 ms). Enter / barcode scans use the
  /// box text immediately, so scanners are never delayed.
  String query = '';
  Timer? _debounce;
  static const maxResults = 50;
  bool reviewing = false;
  String? paymentError;
  final resultKeys = <String, GlobalKey>{};
  String t(String ar, String en) =>
      context.read<AppProvider>().isArabic ? ar : en;

  @override
  void initState() {
    super.initState();
    final amt = context.read<PosProvider>().receivedAmount;
    if (amt > 0) received.text = amt.toStringAsFixed(2);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _debounce?.cancel();
    search.dispose();
    received.dispose();
    searchFocus.dispose();
    resultsScroll.dispose();
    super.dispose();
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final kb = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.f4 &&
        !kb.isControlPressed &&
        !kb.isAltPressed &&
        !kb.isMetaPressed) {
      discount(invoice: kb.isShiftPressed);
      return true;
    }
    return false;
  }

  void run(VoidCallback call) {
    try {
      call();
    } catch (e) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(userErrorText(e))));
    }
  }

  void choose(MedicineModel m, {bool sellAnyway = false}) {
    final pos = context.read<PosProvider>();
    if (pos.saving) return;
    final repo = SupabaseService.instance.repository;
    final product = repo?.productIndex[m.id];
    final unitSize = product?.pack ?? (m.packUnits > 0 ? m.packUnits : 1);
    final availableUnits = (product != null && repo != null)
        ? product.usable(repo.clock())
        : m.stockQuantity;
    final requestedUnits = pos.cartBaseUnitsFor(m.id) + unitSize;
    final shortStock = availableUnits < requestedUnits;
    // Never block silently: expired -> alternatives; zero or insufficient stock
    // -> warning with a 1-click "sell anyway" override plus alternatives.
    if (m.saleStatus.hardBlocked ||
        (shortStock && !sellAnyway && !pos.hasStockOverrideFor(m.id))) {
      setState(() {
        search.clear();
        query = '';
        highlighted = 0;
      });
      SubstituteDialog.show(
        context,
        m,
        availableUnits: availableUnits,
        requestedUnits: requestedUnits,
        onSelectSubstitute: (sub) => choose(sub),
        onSellAnyway: m.saleStatus.hardBlocked
            ? null
            : () => choose(m, sellAnyway: true),
      );
      return;
    }
    run(() => pos.addToCart(m, stockOverride: sellAnyway));
    final size =
        SupabaseService.instance.repository?.productIndex[m.id]?.pack ?? 1;
    cartIndex = pos.cart.indexWhere(
      (c) => c.medicine.id == m.id && c.unitSize == size,
    );
    if (m.needsExpiryDate) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'اتضاف للفاتورة. تنبيه: جزء من رصيد الصنف "تاريخ صلاحية غير محدد" — راجع التاريخ من شاشة المخزون.',
          ),
        ),
      );
    }
    setState(() {
      search.clear();
      query = '';
      highlighted = 0;
    });
    searchFocus.requestFocus();
  }

  void chooseResult() {
    _debounce?.cancel();
    final inventory = context.read<InventoryProvider>();
    final text = search.text.trim();
    if (text.isEmpty) return;
    // A scanner burst ends with Enter: an exact barcode always wins over
    // whatever row was highlighted for the previous query.
    final exact = inventory.exactCodeMatches(text);
    if (exact.length == 1) {
      choose(exact.first);
      return;
    }
    if (exact.length > 1) {
      // One barcode on several items: never guess which one is being sold.
      final repo = SupabaseService.instance.repository;
      final products = exact
          .map((m) => repo?.productIndex[m.id])
          .whereType<Product>()
          .toList();
      setState(() {
        search.clear();
        query = '';
        highlighted = 0;
      });
      if (products.length < 2) {
        choose(exact.first);
        return;
      }
      showBarcodeProductPicker(context, products, barcode: text).then((p) {
        if (!mounted) return;
        final m = p == null ? null : inventory.byId(p.id);
        if (m != null) {
          choose(m);
        } else {
          searchFocus.requestFocus();
        }
      });
      return;
    }
    final matches = inventory.searchAll(search.text);
    if (matches.isNotEmpty) {
      choose(matches[highlighted.clamp(0, matches.length - 1)]);
      return;
    }
    final barcode = RegExp(r'^[0-9٠-٩\s]{6,}$').hasMatch(text);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          barcode
              ? 'الباركود $text مش متسجل على أي صنف. دوّر بالاسم، أو ضيف الباركود للصنف من شاشة المخزون.'
              : 'مفيش صنف بالاسم ده: $text',
        ),
      ),
    );
    // Clear so the next scan doesn't get glued to this one.
    setState(() {
      search.clear();
      query = '';
      highlighted = 0;
    });
    searchFocus.requestFocus();
  }

  KeyEventResult arrows(FocusNode node, KeyEvent event) {
    if (!searchFocus.hasFocus) return KeyEventResult.ignored;
    if ((event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isControlPressed) {
      if (event is KeyDownEvent) chooseResult();
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown,
        up = event.logicalKey == LogicalKeyboardKey.arrowUp;
    if (!down && !up) return KeyEventResult.ignored;
    final matches = visibleMatches(context.read<InventoryProvider>());
    if (matches.isEmpty) return KeyEventResult.handled;
    setState(
      () => highlighted = (highlighted + (down ? 1 : -1)).clamp(
        0,
        matches.length - 1,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = resultKeys[matches[highlighted].id]?.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 120),
        );
      } else if (resultsScroll.hasClients) {
        resultsScroll.jumpTo(
          (highlighted * 160.0).clamp(
            0,
            resultsScroll.position.maxScrollExtent,
          ),
        );
      }
    });
    return KeyEventResult.handled;
  }

  Future<void> discount({bool invoice = false}) async {
    final pos = context.read<PosProvider>();
    if (pos.cart.isEmpty || pos.saving) return;
    final index = cartIndex.clamp(0, pos.cart.length - 1);
    final before = invoice
        ? pos.invoiceDiscountRule
        : pos.cart[index].discountRule;
    var mode = before.mode;
    final value = TextEditingController(
      text: (before.value / 100).toStringAsFixed(2),
    );
    value.selection = TextSelection(
      baseOffset: 0,
      extentOffset: value.text.length,
    );
    String? error;
    final rule = await showDialog<SaleDiscount>(
      context: context,
      builder: (ctx) => ManagedDialog(
        controllers: [value],
        child: StatefulBuilder(
          builder: (ctx, set) {
            void submit() {
              try {
                final rule = SaleDiscount.fromInput(mode, value.text);
                final gross = invoice
                    ? pos.subtotalMinor
                    : piastres(pos.cart[index].customPrice) *
                          pos.cart[index].quantity;
                rule.on(gross);
                Navigator.pop(ctx, rule);
              } catch (e) {
                set(() => error = userErrorText(e));
              }
            }

            return AlertDialog(
              title: Text(
                invoice
                    ? t(
                        'خصم الفاتورة · Shift+F4',
                        'Invoice discount · Shift+F4',
                      )
                    : t('خصم الصنف · F4', 'Item discount · F4'),
              ),
              content: SizedBox(
                width: 400,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        invoice
                            ? t(
                                'على الإجمالي بعد خصومات الأصناف، من غير مصاريف التوصيل.',
                                'Applied after item discounts, excluding delivery.',
                              )
                            : pos.cart[index].medicine.name,
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<DiscountMode>(
                        initialValue: mode,
                        decoration: InputDecoration(
                          labelText: t('نوع الخصم', 'Discount type'),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: DiscountMode.amount,
                            child: Text(t('جنيه', 'EGP')),
                          ),
                          DropdownMenuItem(
                            value: DiscountMode.percent,
                            child: Text(t('نسبة %', 'Percent %')),
                          ),
                        ],
                        onChanged: (v) =>
                            set(() => mode = v ?? DiscountMode.amount),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        key: const ValueKey('discount-value'),
                        controller: value,
                        autofocus: true,
                        onSubmitted: (_) => submit(),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: t(
                            'القيمة — صفر من غير خصم',
                            'Value — zero for no discount',
                          ),
                        ),
                      ),
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(t('إلغاء', 'Cancel')),
                ),
                FilledButton(
                  key: const ValueKey('apply-discount'),
                  onPressed: submit,
                  child: Text(t('تطبيق الخصم', 'Apply discount')),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (rule != null && mounted) {
      run(
        () => invoice
            ? pos.setInvoiceDiscount(rule)
            : pos.setItemDiscount(index, rule),
      );
    }
  }

  Future<void> checkout() async {
    final pos = context.read<PosProvider>();
    final app = context.read<AppProvider>(),
        inventory = context.read<InventoryProvider>();
    final repo = context.read<SessionController>().repository!;
    if (pos.cart.isEmpty ||
        pos.saving ||
        reviewing ||
        !repo.counter ||
        paymentError != null) {
      return;
    }
    reviewing = true;
    try {
      if (received.text.trim().isEmpty) {
        pos.setReceivedAmount(0);
      }
      final short = pos.shortStockLines();
      if (short.isNotEmpty) {
        var shortPopped = false;
        final sellAnyway = await showDialog<bool>(
          context: context,
          builder: (ctx) {
            void closeShort(bool v) {
              if (shortPopped) return;
              shortPopped = true;
              Navigator.pop(ctx, v);
            }

            return AlertDialog(
              title: const Text('الرصيد المسجل مش كفاية'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  for (final l in short)
                    Text(
                      '${l.name}: المسجل ${l.have} وحدة، وانت بتبيع ${l.need} وحدة.',
                    ),
                  const Text(
                    'لو الصنف موجود فعلاً على الرف، دوس «بيع على أي حال»: البيع هيتسجل والصنف هيتعلّم للمراجعة وتحديث الرصيد.',
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => closeShort(false),
                  child: const Text('ارجع أعدّل الكمية'),
                ),
                FilledButton(
                  key: const ValueKey('sell-anyway-short'),
                  onPressed: () => closeShort(true),
                  child: const Text('بيع على أي حال'),
                ),
              ],
            );
          },
        );
        if (sellAnyway != true || !mounted) return;
        pos.allowShortStock(short.map((l) => l.id));
      }
      var reviewPopped = false;
      final result = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          void closeReview(bool v) {
            if (reviewPopped) return;
            reviewPopped = true;
            Navigator.pop(ctx, v);
          }

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
                includeRepeats: false,
              ): () =>
                  closeReview(true),
            },
            child: AlertDialog(
              title: Text(
                t('راجع البيع قبل التسجيل', 'Review sale before saving'),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in pos.cart)
                      Text(
                        '${c.medicine.name} × ${c.quantity} = ${c.totalPrice.toStringAsFixed(2)} ج.م',
                      ),
                    const SizedBox(height: 16),
                    Text(
                      '${t('خصم الفاتورة', 'Invoice discount')}: ${pos.discount.toStringAsFixed(2)} ج.م',
                    ),
                    Text(
                      '${t('الصافي', 'Net')}: ${pos.grandTotal.toStringAsFixed(2)} ج.م',
                      style: Theme.of(ctx).textTheme.titleLarge,
                    ),
                    Text(
                      '${t('المدفوع', 'Paid')}: ${(salePaidMinor(method: pos.paymentMethod, received: piastres(pos.receivedAmount), total: pos.grandTotalMinor) / 100).toStringAsFixed(2)} ج.م',
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => closeReview(false),
                  child: Text(t('ارجع أراجع', 'Back')),
                ),
                FilledButton(
                  key: const ValueKey('confirm-checkout'),
                  onPressed: () => closeReview(true),
                  child: Text(
                    app.printReceiptsEnabled
                        ? t('تأكيد البيع والطباعة', 'Confirm sale and print')
                        : t('تأكيد البيع', 'Confirm sale'),
                  ),
                ),
              ],
            ),
          );
        },
      );
      if (result == true && mounted) {
        final order = await pos.completeSale(
          inventoryProvider: inventory,
          pharmacyName: app.pharmacyName,
          pharmacyPhone: app.pharmacyPhone,
          pharmacyAddress: app.pharmacyAddress,
          currency: app.currency,
          printReceipt: app.printReceiptsEnabled,
          paperWidth: app.receiptWidth,
        );
        if (order != null && mounted) {
          final orders = Provider.of<OrdersProvider?>(context, listen: false);
          if (orders != null) {
            await orders.loadOrders(silent: true);
          }
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                order == null
                    ? pos.error ?? t('البيع ما اتسجّلش', 'Sale was not saved')
                    : app.printReceiptsEnabled
                    ? t(
                        'البيع اتسجّل. الطباعة ما بتكررش البيع.',
                        'Sale saved. Printing does not repeat checkout.',
                      )
                    : t('تم تسجيل البيع بنجاح', 'Sale recorded successfully'),
              ),
            ),
          );
          if (order != null) {
            received.clear();
            cartIndex = -1;
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userErrorText(e))));
      }
    } finally {
      reviewing = false;
      if (mounted) searchFocus.requestFocus();
    }
  }

  Future<void> clear() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('تفضّي الفاتورة؟', 'Clear the cart?')),
        content: Text(
          t('البنود لسه ما اتسجّلتش.', 'These lines have not been posted.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('ارجع', 'Back')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('فضّي الفاتورة', 'Clear cart')),
          ),
        ],
      ),
    );
    if (accepted == true && mounted) {
      context.read<PosProvider>().clearCart();
      received.clear();
    }
  }

  Future<void> quantity(int index) async {
    final pos = context.read<PosProvider>();
    final controller = TextEditingController(
      text: '${pos.cart[index].quantity}',
    );
    String? error;
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => ManagedDialog(
        controllers: [controller],
        child: StatefulBuilder(
          builder: (ctx, set) => AlertDialog(
            title: Text(t('تعديل الكمية', 'Edit quantity')),
            content: TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: t(
                  'كمية صحيحة أكبر من صفر',
                  'Positive whole quantity',
                ),
                errorText: error,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('إلغاء', 'Cancel')),
              ),
              FilledButton(
                onPressed: () {
                  final cleaned = controller.text
                      .replaceAllMapped(
                        RegExp('[٠-٩]'),
                        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
                      )
                      .trim();
                  final q = int.tryParse(cleaned);
                  if (q == null || q <= 0) {
                    set(() => error = t('راجع الكمية', 'Check quantity'));
                    return;
                  }
                  Navigator.pop(ctx, q);
                },
                child: Text(t('تطبيق', 'Apply')),
              ),
            ],
          ),
        ),
      ),
    );
    if (value != null && mounted) run(() => pos.updateQuantity(index, value));
  }

  Future<void> _customer(PosProvider pos) async {
    final name = TextEditingController(text: pos.selectedCustomer?.name),
        phone = TextEditingController(text: pos.selectedCustomer?.phone);
    final customers = await SupabaseService.instance.fetchCustomers();
    const newCustomerOption = '__new__';
    String? chosen = customers.any((c) => c.id == pos.selectedCustomer?.id)
        ? pos.selectedCustomer?.id
        : null;
    if (!mounted) return;
    String? dialogError;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => ManagedDialog(
        controllers: [name, phone],
        child: StatefulBuilder(
          builder: (ctx, setDialog) => AlertDialog(
            title: const Text('حساب العميل'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    DropdownButtonFormField<String>(
                      key: const ValueKey('customer-dropdown'),
                      decoration: const InputDecoration(labelText: 'عميل مسجل'),
                      isExpanded: true,
                      initialValue: chosen ?? newCustomerOption,
                      items: [
                        const DropdownMenuItem(
                          value: newCustomerOption,
                          child: Text('— عميل جديد —'),
                        ),
                        for (final c in customers)
                          DropdownMenuItem(
                            value: c.id,
                            child: Text(
                              c.phone.isEmpty
                                  ? c.name
                                  : '${c.name} · ${c.phone}',
                            ),
                          ),
                      ],
                      onChanged: (id) {
                        setDialog(() {
                          dialogError = null;
                          if (id == null || id == newCustomerOption) {
                            chosen = null;
                            name.clear();
                            phone.clear();
                          } else {
                            chosen = id;
                            final c = customers.firstWhere((c) => c.id == id);
                            name.text = c.name;
                            phone.text = c.phone;
                          }
                        });
                      },
                    ),
                    TextField(
                      key: const ValueKey('customer-name'),
                      controller: name,
                      decoration: const InputDecoration(labelText: 'الاسم'),
                    ),
                    TextField(
                      key: const ValueKey('customer-phone'),
                      controller: phone,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'الهاتف — كود الحساب (اختياري لو فيه اسم)',
                      ),
                    ),
                    if (dialogError != null)
                      Text(
                        dialogError!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const ValueKey('save-customer-dialog'),
                onPressed: () {
                  final normalized = phone.text
                      .replaceAllMapped(
                        RegExp('[٠-٩]'),
                        (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
                      )
                      .replaceAll(RegExp(r'\D'), '');
                  if (chosen == null &&
                      name.text.trim().isEmpty &&
                      normalized.length < 7) {
                    setDialog(
                      () => dialogError =
                          'اختار عميل مسجل، أو اكتب الاسم (أو تليفون 7 أرقام على الأقل).',
                    );
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('حفظ'),
              ),
            ],
          ),
        ),
      ),
    );
    if (accepted != true || !mounted) return;
    final normalized = phone.text
        .replaceAllMapped(
          RegExp('[٠-٩]'),
          (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
        )
        .replaceAll(RegExp(r'\D'), '');
    final rawName = name.text.trim();
    if (chosen != null || rawName.isNotEmpty || normalized.length >= 7) {
      try {
        final effectiveId =
            chosen ?? (normalized.length >= 7 ? normalized : null);
        final existingName = chosen == null
            ? ''
            : customers
                      .where((c) => c.id == chosen)
                      .map((c) => c.name.trim())
                      .firstOrNull ??
                  '';
        final effectiveName = rawName.isNotEmpty
            ? rawName
            : (existingName.isNotEmpty ? existingName : normalized);
        final saved = await SupabaseService.instance.saveCustomer(
          id: effectiveId,
          name: effectiveName,
          phone: normalized.isNotEmpty ? normalized : phone.text.trim(),
        );
        if (mounted) pos.setCustomer(saved);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(userErrorText(e))));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pos = context.watch<PosProvider>(),
        inventory = context.watch<InventoryProvider>();
    context.watch<AppProvider>();
    if (lastFocus != pos.focusRequest) {
      lastFocus = pos.focusRequest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchFocus.requestFocus();
      });
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(
          LogicalKeyboardKey.enter,
          control: true,
          includeRepeats: false,
        ): checkout,
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            searchFocus.requestFocus(),
      },
      child: LayoutBuilder(
        builder: (context, box) {
          final wide =
              box.maxWidth >= 1000 &&
              MediaQuery.textScalerOf(context).scale(14) <= 21;
          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 6, child: catalog(inventory, pos)),
                const VerticalDivider(width: 1),
                Expanded(flex: 5, child: cart(pos)),
              ],
            );
          }
          return DefaultTabController(
            length: 2,
            child: Column(
              children: [
                TabBar(
                  tabs: [
                    Tab(text: t('بحث وأصناف', 'Find products')),
                    Tab(
                      text:
                          '${t('الفاتورة', 'Invoice')} (${pos.grandTotal.toStringAsFixed(2)})',
                    ),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [catalog(inventory, pos), cart(pos)],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<MedicineModel> visibleMatches(InventoryProvider inventory) {
    final all = inventory.searchAll(query);
    return all.length > maxResults ? all.sublist(0, maxResults) : all;
  }

  Widget catalog(InventoryProvider inventory, PosProvider pos) {
    final total = inventory.searchAll(query).length;
    final matches = visibleMatches(inventory),
        colors = Theme.of(context).colorScheme;
    highlighted = highlighted.clamp(
      0,
      matches.isEmpty ? 0 : matches.length - 1,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Focus(
                onKeyEvent: arrows,
                child: TextField(
                  key: const ValueKey('pos-search'),
                  controller: search,
                  focusNode: searchFocus,
                  autofocus: true,
                  onChanged: (v) {
                    _debounce?.cancel();
                    _debounce = Timer(InventoryProvider.searchDebounce, () {
                      if (mounted) {
                        setState(() {
                          query = v;
                          highlighted = 0;
                        });
                      }
                    });
                  },
                  onSubmitted: (_) => chooseResult(),
                  decoration: InputDecoration(
                    labelText: t(
                      'جزء من الاسم، كود الصنف أو الباركود · Ctrl+F',
                      'Part of name, code or barcode · Ctrl+F',
                    ),
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                      tooltip: t('مسح البحث', 'Clear search'),
                      onPressed: () {
                        setState(() {
                          search.clear();
                          query = '';
                        });
                        searchFocus.requestFocus();
                      },
                      icon: const Icon(Icons.close),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    total > matches.length
                        ? 'أول ${matches.length} من $total نتيجة — اكتب أكتر عشان تضيّق البحث · ↑ ↓ ثم Enter'
                        : '${matches.length} نتيجة · ↑ ↓ ثم Enter للاختيار',
                  ),
                  if (Platform.isAndroid)
                    TextButton.icon(
                      icon: const Icon(Icons.qr_code_scanner),
                      label: Text(t('امسح باركود', 'Scan barcode')),
                      onPressed: () async {
                        final code = await Navigator.of(context).push<String>(
                          MaterialPageRoute(
                            builder: (_) => const BarcodeScannerScreen(),
                          ),
                        );
                        if (code != null && mounted) {
                          setState(() {
                            search.text = code;
                            query = code;
                            highlighted = 0;
                          });
                          // Same as a USB scanner: add the item right away.
                          chooseResult();
                        }
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: matches.isEmpty
              ? MissingProductState(query: search.text, allowSale: true)
              : ListView.builder(
                  controller: resultsScroll,
                  itemCount: matches.length,
                  itemBuilder: (context, i) {
                    final m = matches[i];
                    final p =
                        SupabaseService.instance.repository?.productIndex[m.id];
                    final key = resultKeys.putIfAbsent(m.id, () => GlobalKey());
                    return Padding(
                      key: key,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Material(
                        color: i == highlighted
                            ? colors.primaryContainer
                            : colors.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: i == highlighted
                                ? colors.primary
                                : colors.outlineVariant,
                          ),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => choose(m),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  m.name,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                                if (m.nameAr?.isNotEmpty == true &&
                                    m.nameAr != m.name)
                                  Text(m.nameAr!),
                                Text(
                                  '${p?.data['strength'] ?? ''} ${p?.data['dosage_form'] ?? ''} · ${p?.data['source_id'] ?? m.barcode ?? ''}',
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 16,
                                  runSpacing: 8,
                                  children: [
                                    Text(
                                      '${t('العلبة', 'Pack')}: ${((p?.priceFor(p.pack) ?? piastres(m.price)) / 100).toStringAsFixed(2)} ج.م',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    Text(
                                      'الرصيد المتاح: ${m.stockLabel}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                    Text('العلبة = ${p?.pack ?? 1} وحدة'),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    StatusPill.forSale(m.saleStatus),
                                    if (m.needsExpiryDate)
                                      StatusPill.needsReview,
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget cart(PosProvider pos) {
    final repo = context.read<SessionController>().repository!;
    final colors = Theme.of(context).colorScheme;
    // The details scroll; the net total and the checkout button stay pinned
    // at the bottom so they are never below the fold on a laptop or tablet.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: AppResponsiveRow(
                  children: [
                    Text(
                      '${t('الفاتورة الحالية', 'Current invoice')} (${pos.cart.length})',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    if (pos.cart.isNotEmpty)
                      TextButton(
                        onPressed: pos.saving ? null : clear,
                        child: Text(t('فضّي الفاتورة', 'Clear cart')),
                      ),
                  ],
                ),
              ),
              for (var i = 0; i < pos.cart.length; i++) cartRow(pos, i),
              if (pos.cart.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    t(
                      'اختار صنف من البحث. الخصم اختياري وصفر في البداية.',
                      'Choose a product. Discounts are optional and start at zero.',
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${t('بعد خصومات الأصناف', 'After item discounts')}: ${pos.subtotal.toStringAsFixed(2)} ج.م',
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: const ValueKey('invoice-discount'),
                      onPressed: pos.cart.isEmpty || pos.saving
                          ? null
                          : () => discount(invoice: true),
                      icon: const Icon(Icons.percent),
                      label: Text(
                        '${t('خصم الفاتورة · Shift+F4', 'Invoice discount · Shift+F4')}: ${pos.discount.toStringAsFixed(2)} ج.م',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${t('الصافي', 'Net')}: ${pos.grandTotal.toStringAsFixed(2)} ج.م',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    // Only cash or credit: the pharmacy has no card / wallet
                    // integration. Old invoices keep their recorded method.
                    Text(
                      t('الدفع', 'Payment'),
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 4),
                    SegmentedButton<String>(
                      key: const ValueKey('payment-method'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(
                          value: 'cash',
                          icon: const Icon(Icons.payments_outlined),
                          label: Text(t('نقدي', 'Cash')),
                        ),
                        ButtonSegment(
                          value: 'deferred',
                          icon: const Icon(Icons.schedule_outlined),
                          label: Text(t('آجل', 'Credit')),
                        ),
                      ],
                      selected: {
                        pos.paymentMethod == 'deferred' ? 'deferred' : 'cash',
                      },
                      onSelectionChanged: pos.saving
                          ? null
                          : (v) => pos.setPaymentMethod(v.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('received-amount'),
                      controller: received,
                      enabled: !pos.saving,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: t('المدفوع جنيه', 'Paid EGP'),
                        hintText: pos.paymentMethod == 'cash'
                            ? 'فاضي = دفع الصافي بالكامل'
                            : null,
                        errorText: paymentError,
                      ),
                      onChanged: (v) {
                        try {
                          final cleaned = v
                              .replaceAllMapped(
                                RegExp('[٠-٩]'),
                                (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
                              )
                              .replaceAll('٫', '.')
                              .replaceAll(',', '')
                              .trim();
                          final n = cleaned.isEmpty ? 0 : num.parse(cleaned);
                          piastres(n);
                          pos.setReceivedAmount(n.toDouble());
                          setState(() => paymentError = null);
                        } catch (_) {
                          pos.setReceivedAmount(0);
                          setState(
                            () => paymentError = t(
                              'اكتب مبلغ صحيح بحد أقصى رقمين بعد العلامة',
                              'Enter a valid amount with at most two decimal places',
                            ),
                          );
                        }
                      },
                    ),
                    TextButton(
                      onPressed: pos.saving
                          ? null
                          : () {
                              pos.setReceivedAmount(pos.grandTotal);
                              received.text = pos.grandTotal.toStringAsFixed(2);
                              setState(() => paymentError = null);
                            },
                      child: Text(t('المدفوع نفس الصافي', 'Pay exact total')),
                    ),
                    Text(
                      '${t('الباقي للعميل', 'Change')}: ${pos.changeDue.toStringAsFixed(2)} ج.م',
                    ),
                    TextButton.icon(
                      onPressed: pos.saving ? null : () => _customer(pos),
                      icon: const Icon(Icons.person_outline),
                      label: Text(
                        pos.selectedCustomer?.name ??
                            t('عميل للآجل', 'Customer for credit'),
                      ),
                    ),
                    if (pos.deliveryFee != 0)
                      Text(
                        '${t('التوصيل', 'Delivery')}: ${pos.deliveryFee.toStringAsFixed(2)} ج.م',
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Material(
          key: const ValueKey('checkout-footer'),
          color: colors.surfaceContainerHigh,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${t('الصافي', 'Net')}: ${pos.grandTotal.toStringAsFixed(2)} ج.م'
                    '${pos.paymentMethod == 'deferred' ? ' · ${t('آجل', 'Credit')}' : ''}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    key: const ValueKey('review-checkout'),
                    onPressed: pos.cart.isEmpty || pos.saving || !repo.counter
                        ? null
                        : checkout,
                    icon: pos.saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check),
                    label: Text(
                      t(
                        'مراجعة وإتمام البيع · Ctrl+Enter',
                        'Review checkout · Ctrl+Enter',
                      ),
                    ),
                  ),
                  if (!repo.counter)
                    Text(
                      t(
                        'البيع من جهاز متفعّل ككاشير. فعّل الجهاز ده من الإعدادات ← أجهزة الكاشير.',
                        'Sales run on a counter device. Activate this device in Settings → Counter devices.',
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget cartRow(PosProvider pos, int i) {
    final c = pos.cart[i],
        p = SupabaseService.instance.repository?.products
            .where((p) => p.id == c.medicine.id)
            .firstOrNull;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      color: cartIndex == i
          ? Theme.of(context).colorScheme.surfaceContainerLow
          : null,
      child: InkWell(
        onTap: () {
          setState(() => cartIndex = i);
          pos.selectedProductId = c.manual ? null : c.medicine.id;
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                c.medicine.name,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (c.manual)
                Text(
                  t(
                    'بند يدوي — من غير خصم مخزون أو ربح معروف',
                    'Manual line — no stock deduction or known margin',
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    key: ValueKey('decrease-qty-$i'),
                    tooltip: t('تقليل الكمية', 'Decrease quantity'),
                    onPressed: pos.saving || !pos.canDecrementQuantity(i)
                        ? null
                        : () => run(() => pos.decrementQuantity(i)),
                    icon: const Icon(Icons.remove),
                  ),
                  OutlinedButton(
                    onPressed: pos.saving ? null : () => quantity(i),
                    child: Text('${t('الكمية', 'Quantity')}: ${c.quantity}'),
                  ),
                  if (p != null && p.pack > 1)
                    DropdownButton<int>(
                      value: c.unitSize,
                      items: [
                        for (final unit in {
                          p.pack,
                          1,
                          if (p.data['strip_units'] != null)
                            p.data['strip_units'] as int,
                        })
                          DropdownMenuItem(
                            value: unit,
                            child: Text(
                              unit == p.pack
                                  ? t('علبة', 'Pack')
                                  : unit == 1
                                  ? t('جزء', 'Part')
                                  : '${t('وحدة', 'Unit')} ($unit)',
                            ),
                          ),
                      ],
                      onChanged: pos.saving
                          ? null
                          : (v) {
                              if (v != null) run(() => pos.setUnit(i, v));
                            },
                    ),
                  IconButton(
                    key: ValueKey('increase-qty-$i'),
                    tooltip: t('زيادة الكمية', 'Increase quantity'),
                    onPressed: pos.saving
                        ? null
                        : () =>
                              run(() => pos.updateQuantity(i, c.quantity + 1)),
                    icon: const Icon(Icons.add),
                  ),
                  IconButton(
                    tooltip: t('حذف البند', 'Remove line'),
                    onPressed: pos.saving
                        ? null
                        : () => run(() => pos.removeFromCart(i)),
                    icon: const Icon(Icons.delete_outline),
                  ),
                  TextButton.icon(
                    onPressed: pos.saving
                        ? null
                        : () {
                            setState(() => cartIndex = i);
                            discount();
                          },
                    icon: const Icon(Icons.percent),
                    label: Text(t('خصم البند · F4', 'Item discount · F4')),
                  ),
                  if (!c.manual)
                    IconButton(
                      tooltip: t(
                        'حركة الصنف · Ctrl+H',
                        'Product movement · Ctrl+H',
                      ),
                      onPressed: () => openPharmacyPage(
                        context,
                        ProductMovementScreen(productId: c.medicine.id),
                        title: t('حركة الصنف', 'Product movement'),
                      ),
                      icon: const Icon(Icons.swap_vert),
                    ),
                ],
              ),
              Text(
                '${t('قبل الخصم', 'Before discount')}: ${(c.customPrice * c.quantity).toStringAsFixed(2)} · ${t('الخصم', 'Discount')}: ${c.lineDiscount.toStringAsFixed(2)} · ${t('الصافي', 'Net')}: ${c.totalPrice.toStringAsFixed(2)} ج.م',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
