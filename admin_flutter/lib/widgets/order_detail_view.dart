import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../core/constants.dart';
import '../models/medicine_model.dart';
import '../models/order_item_model.dart';
import '../models/order_model.dart';
import '../providers/app_provider.dart';
import '../providers/inventory_provider.dart';
import '../providers/orders_provider.dart';
import '../services/receipt_service.dart';
import 'prescription_viewer_dialog.dart';
import 'substitute_dialog.dart';

class OrderDetailView extends StatefulWidget {
  final OrderModel order;
  final VoidCallback? onClose;

  const OrderDetailView({super.key, required this.order, this.onClose});

  @override
  State<OrderDetailView> createState() => _OrderDetailViewState();
}

class _OrderDetailViewState extends State<OrderDetailView> {
  late TextEditingController _driverController;
  late TextEditingController _deliveryFeeController;
  late TextEditingController _discountController;
  late TextEditingController _adminNotesController;

  @override
  void initState() {
    super.initState();
    _driverController = TextEditingController(
      text: widget.order.assignedDriver ?? '',
    );
    _deliveryFeeController = TextEditingController(
      text: widget.order.deliveryFee.toStringAsFixed(0),
    );
    _discountController = TextEditingController(
      text: widget.order.discount.toStringAsFixed(0),
    );
    _adminNotesController = TextEditingController(
      text: widget.order.adminNotes ?? '',
    );
  }

  @override
  void didUpdateWidget(covariant OrderDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.order.id != widget.order.id) {
      _driverController.text = widget.order.assignedDriver ?? '';
      _deliveryFeeController.text = widget.order.deliveryFee.toStringAsFixed(0);
      _discountController.text = widget.order.discount.toStringAsFixed(0);
      _adminNotesController.text = widget.order.adminNotes ?? '';
    }
  }

  @override
  void dispose() {
    _driverController.dispose();
    _deliveryFeeController.dispose();
    _discountController.dispose();
    _adminNotesController.dispose();
    super.dispose();
  }

  void _saveFinancials() {
    final fee = double.tryParse(_deliveryFeeController.text) ?? 0.0;
    final disc = double.tryParse(_discountController.text) ?? 0.0;
    final orders = context.read<OrdersProvider>();

    orders.updateFinancials(
      orderId: widget.order.id,
      deliveryFee: fee,
      discount: disc,
      paymentStatus: widget.order.paymentStatus,
      paymentMethod: widget.order.paymentMethod,
      adminNotes: _adminNotesController.text.trim(),
    );

    if (_driverController.text.trim() != widget.order.assignedDriver) {
      orders.assignDriver(widget.order.id, _driverController.text.trim());
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم حفظ بيانات الحساب والتوصيل')),
    );
  }

  void _showAddMedicineDialog() {
    final inventory = context.read<InventoryProvider>();
    final orders = context.read<OrdersProvider>();
    MedicineModel? selectedMed;
    int quantity = 1;
    final dosageController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text('إضافة دواء للطلب'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Autocomplete<MedicineModel>(
                      displayStringForOption: (med) =>
                          '${med.name} (${med.nameAr ?? ''}) - ${med.price} ج.م [رصيد: ${med.stockQuantity}]',
                      optionsBuilder: (textEditingValue) {
                        if (textEditingValue.text.isEmpty) {
                          return inventory.medicines.take(8);
                        }
                        final q = textEditingValue.text.toLowerCase();
                        return inventory.medicines.where(
                          (m) =>
                              m.name.toLowerCase().contains(q) ||
                              (m.nameAr ?? '').toLowerCase().contains(q) ||
                              m.genericName.toLowerCase().contains(q) ||
                              (m.barcode ?? '').contains(q),
                        );
                      },
                      onSelected: (med) {
                        setDialogState(() {
                          selectedMed = med;
                        });
                      },
                      fieldViewBuilder:
                          (context, controller, focusNode, onFieldSubmitted) {
                            return TextField(
                              controller: controller,
                              focusNode: focusNode,
                              autofocus: true,
                              decoration: const InputDecoration(
                                labelText:
                                    'ابحث عن الدواء بالاسم أو المادة الفعالة',
                                prefixIcon: Icon(Icons.search_rounded),
                                border: OutlineInputBorder(),
                              ),
                            );
                          },
                    ),
                    if (selectedMed != null) ...[
                      SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'السعر: ${selectedMed!.price} ج.م',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                            Text(
                              'الرصيد: ${selectedMed!.stockQuantity}',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: AppColors.status(
                                  context,
                                  selectedMed!.stockColor,
                                ).foreground,
                              ),
                            ),
                            if (selectedMed!.stockQuantity <= 0)
                              TextButton.icon(
                                icon: Icon(Icons.swap_horiz_rounded, size: 16),
                                label: Text('البدائل'),
                                onPressed: () {
                                  SubstituteDialog.show(
                                    context,
                                    selectedMed!,
                                    onSelectSubstitute: (sub) {
                                      setDialogState(() {
                                        selectedMed = sub;
                                      });
                                    },
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                      SizedBox(height: 12),
                      Row(
                        children: [
                          Text('الكمية: '),
                          IconButton(
                            icon: Icon(Icons.remove_circle_outline),
                            onPressed: () {
                              if (quantity > 1) {
                                setDialogState(() => quantity--);
                              }
                            },
                          ),
                          Text(
                            '$quantity',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.add_circle_outline),
                            onPressed: () {
                              setDialogState(() => quantity++);
                            },
                          ),
                          const Spacer(),
                          Text(
                            'الإجمالي: ${(selectedMed!.price * quantity).toStringAsFixed(1)} ج.م',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: 12),
                      TextField(
                        controller: dosageController,
                        decoration: const InputDecoration(
                          labelText: 'تعليمات الجرعة (اختياري)',
                          hintText: 'مثال: قرص 3 مرات يومياً بعد الأكل',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text('إلغاء'),
                ),
                ElevatedButton(
                  onPressed: selectedMed == null
                      ? null
                      : () {
                          final item = OrderItemModel(
                            id: const Uuid().v4(),
                            orderId: widget.order.id,
                            medicineId: selectedMed!.id,
                            medicineName: selectedMed!.name,
                            dosageForm: selectedMed!.dosageForm,
                            quantity: quantity,
                            unitPrice: selectedMed!.price,
                            totalPrice: selectedMed!.price * quantity,
                            instructions: dosageController.text.trim().isEmpty
                                ? null
                                : dosageController.text.trim(),
                          );
                          orders.addItemToOrder(widget.order.id, item);
                          Navigator.of(ctx).pop();
                        },
                  child: Text('إضافة للطلب'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppProvider>();
    final orders = context.watch<OrdersProvider>();
    final isDark = app.isDarkMode;

    return Container(
      color: isDark ? AppColors.surfaceDark : Colors.white,
      child: Column(
        children: [
          // Header Bar
          _buildDetailHeader(context, app, orders),
          const Divider(height: 1),

          // Scrollable Body
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Status Workflow Stepper
                  _buildStatusStepper(orders),
                  SizedBox(height: 16),

                  // Customer Contact & Delivery Info Card
                  _buildCustomerCard(app, orders),
                  SizedBox(height: 16),

                  // Prescription Image Viewer Section (if attached)
                  if (widget.order.prescriptions.isNotEmpty) ...[
                    _buildPrescriptionSection(),
                    SizedBox(height: 16),
                  ],

                  // Dispensed Medications Table
                  _buildMedicinesTable(orders),
                  SizedBox(height: 16),

                  // Financials & Courier Assignment
                  _buildFinancialAndDispatchCard(app),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailHeader(
    BuildContext context,
    AppProvider app,
    OrdersProvider orders,
  ) {
    final orderCode = widget.order.id
        .substring(0, widget.order.id.length > 8 ? 8 : widget.order.id.length)
        .toUpperCase();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'طلب روشتة: RX-$orderCode',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.status(
                        context,
                        widget.order.status.color,
                      ).background,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      widget.order.status.value,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: AppColors.status(
                          context,
                          widget.order.status.color,
                        ).foreground,
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                'العميل: ${widget.order.customerName}',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const Spacer(),
          // Print Receipt Button
          FilledButton.icon(
            icon: Icon(Icons.print_rounded, size: 18),
            label: Text('طباعة البون'),
            onPressed: () {
              ReceiptService.printOrderReceipt(
                order: widget.order,
                pharmacyName: app.pharmacyName,
                pharmacyPhone: app.pharmacyPhone,
                pharmacyAddress: app.pharmacyAddress,
                currency: app.currency,
              );
            },
          ),
          if (widget.onClose != null) ...[
            SizedBox(width: 8),
            IconButton(
              icon: Icon(Icons.close_rounded),
              onPressed: widget.onClose,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatusStepper(OrdersProvider orders) {
    final statuses = [
      OrderStatus.newOrder,
      OrderStatus.confirmed,
      OrderStatus.preparing,
      OrderStatus.outForDelivery,
      OrderStatus.delivered,
    ];

    final currentIndex = statuses.indexOf(widget.order.status);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? AppColors.surfaceDarkElevated
            : Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).brightness == Brightness.dark
              ? AppColors.borderDark
              : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'مراحل تنفيذ الطلب (Order Pipeline):',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
          SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: statuses.asMap().entries.map((entry) {
                final idx = entry.key;
                final status = entry.value;
                final isDoneOrCurrent = currentIndex >= idx;
                final isCurrent = widget.order.status == status;
                final colors = AppColors.status(context, status.color);

                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      onTap: () => orders.updateStatus(widget.order.id, status),
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: isDoneOrCurrent
                              ? colors.background
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: isDoneOrCurrent
                                ? colors.border
                                : Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isCurrent
                                  ? Icons.check_circle_rounded
                                  : status.icon,
                              size: 14,
                              color: isDoneOrCurrent
                                  ? colors.icon
                                  : Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                            ),
                            SizedBox(width: 4),
                            Text(
                              _statusTitle(status),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: isDoneOrCurrent
                                    ? colors.foreground
                                    : Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (idx < statuses.length - 1)
                      Container(
                        width: 24,
                        height: 2,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        color: currentIndex > idx
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                  ],
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomerCard(AppProvider app, OrdersProvider orders) {
    final isDark = app.isDarkMode;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDarkElevated : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.order.customerName,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      '📞 ${widget.order.phone}',
                      style: TextStyle(fontSize: 14),
                    ),
                    SizedBox(height: 4),
                    Text(
                      '📍 ${widget.order.deliveryAddress}',
                      style: TextStyle(
                        fontSize: 13,
                        color: isDark
                            ? Theme.of(context).colorScheme.onSurfaceVariant
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (widget.order.notes != null &&
                        widget.order.notes!.isNotEmpty) ...[
                      SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.status(
                            context,
                            AppColors.statusNew,
                          ).background,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '📝 ملاحظة العميل: ${widget.order.notes}',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.readableStatus(
                              AppColors.statusNew,
                              Theme.of(context).brightness,
                            ),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // WhatsApp and Call Actions
              Column(
                children: [
                  ElevatedButton.icon(
                    icon: Icon(Icons.chat_rounded, size: 16),
                    label: Text('واتساب العميل'),
                    onPressed: () =>
                        orders.openWhatsApp(widget.order, app.pharmacyName),
                  ),
                  SizedBox(height: 6),
                  OutlinedButton.icon(
                    icon: Icon(Icons.phone_rounded, size: 16),
                    label: Text('اتصال مباشر'),
                    onPressed: () => orders.makePhoneCall(widget.order.phone),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPrescriptionSection() {
    final pres = widget.order.prescriptions.first;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).colorScheme.tertiaryContainer,
        ),
      ),
      child: Row(
        children: [
          // Image thumbnail
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 80,
              height: 80,
              child: Image.network(
                pres.publicUrl,
                fit: BoxFit.cover,
                errorBuilder: (ctx, err, stack) => Container(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  child: Icon(Icons.broken_image),
                ),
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
                    Icon(
                      Icons.document_scanner_rounded,
                      color: Theme.of(context).colorScheme.onTertiaryContainer,
                      size: 18,
                    ),
                    SizedBox(width: 6),
                    Text(
                      'صورة الروشتة المرفقة من الموقع',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: Theme.of(
                          context,
                        ).colorScheme.onTertiaryContainer,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 4),
                Text(
                  'انقر لعرض الروشتة وتكبيرها وتدويرها لتحديد وقراءة الأدوية المصروفة.',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          FilledButton.icon(
            icon: Icon(Icons.zoom_in_rounded, size: 18),
            label: Text('تكبير ومعاينة'),
            onPressed: () {
              PrescriptionViewerDialog.show(
                context,
                pres,
                widget.order.customerName,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMedicinesTable(OrdersProvider orders) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final items = widget.order.items;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDarkElevated : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.medication_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    SizedBox(width: 8),
                    Text(
                      'أدوية الطلب (${items.length})',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ],
                ),
                FilledButton.tonalIcon(
                  icon: Icon(Icons.add_rounded, size: 18),
                  label: Text('إضافة دواء'),
                  onPressed: _showAddMedicineDialog,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Column(
                  children: [
                    Icon(
                      Icons.playlist_add_rounded,
                      size: 36,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    SizedBox(height: 6),
                    Text(
                      'لسه مفيش أدوية في الطلب. اضغط "إضافة دواء" واختار الأصناف والكميات من الروشتة.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length,
              separatorBuilder: (ctx, i) => const Divider(height: 1),
              itemBuilder: (ctx, index) {
                final item = items[index];
                return ListTile(
                  title: Text(
                    item.medicineName,
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: item.instructions != null
                      ? Text('💊 ${item.instructions}')
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${item.quantity} × ${item.unitPrice.toStringAsFixed(1)} = ${item.totalPrice.toStringAsFixed(1)} ج.م',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      SizedBox(width: 8),
                      IconButton(
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        onPressed: () => orders.removeItemFromOrder(
                          widget.order.id,
                          item.id,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildFinancialAndDispatchCard(AppProvider app) {
    final isDark = app.isDarkMode;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDarkElevated : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'الحسابات وتفاصيل التوصيل',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
          SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _driverController,
                  decoration: const InputDecoration(
                    labelText: 'الطيار / مندوب التوصيل',
                    hintText: 'مثال: ك/ محمود سعيد',
                    prefixIcon: Icon(Icons.delivery_dining_rounded),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _deliveryFeeController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'سعر التوصيل (ج.م)',
                    prefixIcon: Icon(Icons.local_shipping_rounded),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _discountController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'الخصم (ج.م)',
                    prefixIcon: Icon(Icons.discount_rounded),
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 12),
          TextField(
            controller: _adminNotesController,
            decoration: const InputDecoration(
              labelText: 'ملاحظات الصيدلية الداخلية (خاصة بالإدارة)',
              hintText: 'أي ملاحظات خاصة بتركيبات أو استفسار الطبيب...',
              border: OutlineInputBorder(),
            ),
          ),
          SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'المجموع قبل الخصم والتوصيل: ${widget.order.totalAmount.toStringAsFixed(2)} ${app.currency}',
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    'المطلوب تحصيله: ${widget.order.netTotal.toStringAsFixed(2)} ${app.currency}',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ],
              ),
              FilledButton.icon(
                icon: Icon(Icons.save_rounded),
                label: Text('حفظ التعديلات'),
                onPressed: _saveFinancials,
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _statusTitle(OrderStatus status) {
    switch (status) {
      case OrderStatus.newOrder:
        return '1. جديد';
      case OrderStatus.confirmed:
        return '2. تأكيد';
      case OrderStatus.preparing:
        return '3. تحضير';
      case OrderStatus.outForDelivery:
        return '4. دليفري';
      case OrderStatus.delivered:
        return '5. تم التسليم';
      case OrderStatus.cancelled:
        return 'ملغي';
    }
  }
}
