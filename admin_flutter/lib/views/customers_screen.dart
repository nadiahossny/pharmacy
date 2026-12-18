import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/constants.dart';
import '../core/session_controller.dart';
import '../data/catalog_search.dart';
import '../data/ledger.dart';
import '../widgets/app_layout.dart';
import '../widgets/managed_dialog.dart';
import '../core/supabase_service.dart';
import '../models/customer_model.dart';
import '../providers/app_provider.dart';

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key});

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  List<CustomerModel> _customers = [];
  bool _isLoading = true;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _loadCustomers();
  }

  Future<void> _loadCustomers() async {
    setState(() => _isLoading = true);
    final data = await SupabaseService.instance.fetchCustomers();
    if (mounted) {
      setState(() {
        _customers = data;
        _isLoading = false;
      });
    }
  }

  void _showAddCustomerDialog() {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final addressCtrl = TextEditingController();
    final notesCtrl = TextEditingController();

    showDialog<void>(
      context: context,
      builder: (ctx) {
        String? dialogError;
        var saving = false;
        return ManagedDialog(
          controllers: [nameCtrl, phoneCtrl, addressCtrl, notesCtrl],
          child: StatefulBuilder(
            builder: (ctx, setDialog) => AlertDialog(
              scrollable: true,
              title: const Text('إضافة عميل جديد'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'اسم العميل *',
                        prefixIcon: Icon(Icons.person_rounded),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: phoneCtrl,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'رقم الهاتف (اختياري)',
                        prefixIcon: Icon(Icons.phone_rounded),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: addressCtrl,
                      decoration: const InputDecoration(
                        labelText: 'العنوان',
                        prefixIcon: Icon(Icons.location_on_rounded),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: notesCtrl,
                      decoration: const InputDecoration(
                        labelText: 'ملاحظات طبية / أمراض مزمنة',
                        hintText: 'ضغط، سكر، حساسية أدوية معينة...',
                        prefixIcon: Icon(Icons.medical_information_rounded),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (dialogError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        dialogError!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('إلغاء'),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          final rawName = nameCtrl.text.trim();
                          if (rawName.isEmpty) {
                            setDialog(() => dialogError = 'اكتب اسم العميل.');
                            return;
                          }
                          setDialog(() {
                            saving = true;
                            dialogError = null;
                          });
                          try {
                            final digits = phoneCtrl.text
                                .replaceAllMapped(
                                  RegExp('[٠-٩]'),
                                  (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
                                )
                                .replaceAll(RegExp(r'\D'), '');
                            await SupabaseService.instance.saveCustomer(
                              id: digits.length >= 7 ? digits : null,
                              name: rawName,
                              phone: digits.isNotEmpty
                                  ? digits
                                  : phoneCtrl.text.trim(),
                              address: addressCtrl.text.trim(),
                              chronicNotes: notesCtrl.text.trim(),
                            );
                            if (!ctx.mounted) return;
                            Navigator.of(ctx).pop();
                            await _loadCustomers();
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('تمت إضافة العميل بنجاح'),
                                ),
                              );
                            }
                          } catch (e) {
                            if (!ctx.mounted) return;
                            setDialog(() {
                              saving = false;
                              dialogError = userErrorText(e);
                            });
                          }
                        },
                  child: const Text('حفظ العميل'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _settleDebt(CustomerModel customer) {
    final amountCtrl = TextEditingController(
      text: customer.creditBalance.toStringAsFixed(2),
    );

    showDialog<void>(
      context: context,
      builder: (ctx) {
        String? dialogError;
        var saving = false;
        return ManagedDialog(
          controllers: [amountCtrl],
          child: StatefulBuilder(
            builder: (ctx, setDialog) => AlertDialog(
              scrollable: true,
              title: Text('سداد حساب آجل: ${customer.name}'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'الرصيد المدين المستحق: ${customer.creditBalance.toStringAsFixed(2)} ج.م',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: amountCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'المبلغ المسدد الآن (ج.م)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      dialogError!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('إلغاء'),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          final cleaned = amountCtrl.text
                              .replaceAllMapped(
                                RegExp('[٠-٩]'),
                                (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
                              )
                              .replaceAll('٫', '.')
                              .trim();
                          final paid = num.tryParse(cleaned);
                          if (paid == null || paid <= 0) {
                            setDialog(
                              () => dialogError = 'اكتب مبلغ أكبر من صفر.',
                            );
                            return;
                          }
                          setDialog(() {
                            saving = true;
                            dialogError = null;
                          });
                          try {
                            final repo = SupabaseService.instance.repository;
                            if (repo == null) {
                              throw StateError('سجل دخول الأول.');
                            }
                            await repo.recordPayment(
                              partyId: customer.id,
                              amount: piastres(paid),
                              type: 'customer_payment',
                              reason: 'سداد حساب آجل',
                            );
                            if (!ctx.mounted) return;
                            Navigator.of(ctx).pop();
                            await _loadCustomers();
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('تم تسجيل سداد المبلغ بنجاح'),
                                ),
                              );
                            }
                          } catch (e) {
                            if (!ctx.mounted) return;
                            setDialog(() {
                              saving = false;
                              dialogError = userErrorText(e);
                            });
                          }
                        },
                  child: const Text('تسجيل السداد'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppProvider>();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final filtered = _customers.where((c) {
      if (_searchQuery.isEmpty) return true;
      final q = searchText(_searchQuery);
      return searchText(c.name).contains(q) || searchText(c.phone).contains(q);
    }).toList();

    final totalDebt = _customers.fold(0.0, (sum, c) => sum + c.creditBalance);

    return Column(
      children: [
        // Header & Quick Stat Bar
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: isDark ? AppColors.surfaceDark : Colors.white,
            border: Border(
              bottom: BorderSide(
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
            ),
          ),
          child: AppResponsiveRow(
            breakpoint: 1000,
            children: [
              Expanded(
                child: TextField(
                  onChanged: (val) => setState(() => _searchQuery = val.trim()),
                  decoration: InputDecoration(
                    hintText: 'ابحث عن عميل بالاسم أو رقم الهاتف...',
                    prefixIcon: Icon(Icons.search_rounded),
                    isDense: true,
                    filled: true,
                    fillColor: isDark
                        ? AppColors.surfaceDarkElevated
                        : Theme.of(context).colorScheme.surfaceContainerLow,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              SizedBox(width: 16),
              Container(
                constraints: const BoxConstraints(maxWidth: 400),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.status(
                    context,
                    AppColors.statusNew,
                  ).background,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: AppColors.status(
                      context,
                      AppColors.statusNew,
                    ).background,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.account_balance_wallet_rounded,
                      color: AppColors.readableStatus(
                        AppColors.statusNew,
                        Theme.of(context).brightness,
                      ),
                      size: 20,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'إجمالي الآجل (الديون): ${totalDebt.toStringAsFixed(2)} ${app.currency}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: AppColors.readableStatus(
                            AppColors.statusNew,
                            Theme.of(context).brightness,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: 12),
              FilledButton.icon(
                icon: Icon(Icons.person_add_rounded),
                label: Text('عميل جديد'),
                onPressed: _showAddCustomerDialog,
              ),
            ],
          ),
        ),

        // Customers List
        Expanded(
          child: _isLoading
              ? Center(child: CircularProgressIndicator())
              : filtered.isEmpty
              ? Center(child: Text('لا يوجد عملاء'))
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filtered.length,
                  separatorBuilder: (ctx, i) => SizedBox(height: 12),
                  itemBuilder: (ctx, index) {
                    final c = filtered[index];
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.surfaceDarkElevated
                            : Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isDark
                              ? AppColors.borderDark
                              : AppColors.borderLight,
                        ),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Theme.of(
                              context,
                            ).colorScheme.primaryContainer,
                            child: Text(
                              c.name.isNotEmpty ? c.name[0] : 'C',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ),
                          SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      c.name,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 15,
                                      ),
                                    ),
                                    SizedBox(width: 10),
                                    Text(
                                      '📞 ${c.phone}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                                if (c.address != null) ...[
                                  SizedBox(height: 2),
                                  Text(
                                    '📍 ${c.address}',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ],
                                if (c.chronicNotes != null) ...[
                                  SizedBox(height: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.status(
                                        context,
                                        AppColors.statusCancelled,
                                      ).background,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '⚠️ ${c.chronicNotes}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: AppColors.status(
                                          context,
                                          AppColors.statusCancelled,
                                        ).foreground,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                c.hasDebt
                                    ? 'آجل: ${c.creditBalance.toStringAsFixed(2)} ${app.currency}'
                                    : 'خالص (لا يوجد ديون)',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                  color: c.hasDebt
                                      ? AppColors.statusCancelled
                                      : AppColors.statusDelivered,
                                ),
                              ),
                              if (c.hasDebt) ...[
                                SizedBox(height: 6),
                                OutlinedButton(
                                  onPressed: () => _settleDebt(c),
                                  child: Text(
                                    'سداد الحساب',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
