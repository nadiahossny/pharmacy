/// Plain Egyptian-Arabic titles for ledger documents, so lists never show
/// raw keys like "pharmafly_purchase" or ISO dates.
library;

import 'ledger.dart' show Json;

const _typeLabels = {
  'sale': 'فاتورة بيع',
  'pharmafly_sale': 'فاتورة بيع (فارمافلاي)',
  'purchase': 'فاتورة شراء',
  'pharmafly_purchase': 'فاتورة شراء (فارمافلاي)',
  'customer_return': 'مرتجع عميل',
  'supplier_return': 'مرتجع لمورد',
  'stock_receipt': 'استلام بضاعة',
  'stock_adjustment': 'تسوية جرد',
  'adjustment_request': 'طلب تسوية',
  'return_request': 'طلب مرتجع',
  'shortage_request': 'طلب نواقص',
  'batch_verification': 'مراجعة صلاحية',
  'reconciliation': 'مطابقة نقدية',
  'historical_archive': 'أرشيف قديم',
  'supplier_payment': 'سداد مورد',
  'customer_payment': 'تحصيل من عميل',
  'customer_refund': 'رد نقدية لعميل',
  'supplier_refund': 'استرداد من مورد',
  'expense': 'مصروف',
  'invoice_import': 'استيراد فاتورة ذكي',
};

const _months = [
  'يناير',
  'فبراير',
  'مارس',
  'أبريل',
  'مايو',
  'يونيو',
  'يوليو',
  'أغسطس',
  'سبتمبر',
  'أكتوبر',
  'نوفمبر',
  'ديسمبر',
];

String documentTypeLabel(Json d) {
  final type = '${d['type'] ?? ''}';
  final isReturn = d['is_return'] == true;
  if (isReturn && (type == 'purchase' || type == 'pharmafly_purchase')) {
    return type == 'pharmafly_purchase'
        ? 'مرتجع مشتريات (فارمافلاي)'
        : 'مرتجع مشتريات';
  }
  if (type == 'purchase' && d['voided'] == true) {
    return 'فاتورة مشتريات (ملغاة)';
  }
  return _typeLabels[type] ?? 'مستند';
}

/// "25 أكتوبر 2026" for a date-only value; adds the time ("· 3:05 م")
/// only when the stored value carries a real time of day.
String friendlyDate(Object? value) {
  final raw = '${value ?? ''}'.trim();
  if (raw.isEmpty) return '';
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final dateOnly = raw.length <= 10 || raw.contains('T00:00:00');
  final d = dateOnly ? parsed : parsed.toLocal();
  final date = '${d.day} ${_months[d.month - 1]} ${d.year}';
  if (dateOnly) return date;
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$date · $h:$m ${d.hour < 12 ? 'ص' : 'م'}';
}

/// Short human-readable document reference without raw 36-char UUIDs.
String shortDocumentRef(Json d) {
  final number = '${d['invoice_number'] ?? d['reference'] ?? d['sale_id'] ?? ''}'.trim();
  if (number.isNotEmpty) return number;
  final id = '${d['id'] ?? ''}'.trim();
  if (id.isEmpty) return '—';
  final short = id.length > 8 ? id.substring(0, 8) : id;
  return '#${short.toUpperCase()}';
}

String paymentMethodLabel(Object? raw) {
  final value = '${raw ?? ''}'.trim();
  if (value.isEmpty) return 'نقدي';
  return switch (value.toLowerCase()) {
    'cash' => 'نقدي',
    'deferred' || 'credit' => 'آجل',
    'card' => 'كارت',
    'vodafone_cash' || 'wallet' => 'محفظة',
    _ => value,
  };
}

String draftTitleLabel(Json d) {
  final type = '${d['type'] ?? ''}';
  final label = switch (type) {
    'purchase' => 'مسودة فاتورة شراء',
    'photo_medicine' => 'صورة علبة دواء للمراجعة',
    'photo_invoice' => 'صورة فاتورة للمراجعة',
    'return_request' => 'طلب مرتجع',
    'adjustment_request' => 'طلب تسوية جرد',
    'shortage_request' => 'طلب نواقص',
    _ => _typeLabels[type] ?? 'مسودة',
  };
  return '$label · ${shortDocumentRef(d)}';
}

String importKindLabel(String? kind) => switch (kind) {
  'products' => 'دليل الأصناف',
  'stockSnapshot' => 'رصيد مخزون افتتاحي',
  'suppliers' => 'دليل الموردين',
  'customers' => 'دليل العملاء',
  'openingBalances' => 'أرصدة افتتاحية',
  'history' => 'أرشيف تاريخي',
  'vendor_invoice' => 'فاتورة مشتريات',
  'nawakes' => 'نواقص',
  _ => 'استيراد بيانات',
};

String mirrorOperationLabel(String? op) {
  if (op == null || op.trim().isEmpty) return 'حركة';
  return _typeLabels[op] ??
      switch (op) {
        'sale' => 'فاتورة بيع',
        'purchase' => 'فاتورة شراء',
        'payment' => 'حركة نقدية',
        'return' => 'مرتجع',
        _ => 'حركة',
      };
}

/// "فاتورة شراء (فارمافلاي) رقم 110814 · المورد: ابن سينا"
String documentTitle(Json d) {
  final parts = <String>[documentTypeLabel(d)];
  final number = d['invoice_number'] ?? d['reference'] ?? d['sale_id'];
  if (number != null && '$number'.trim().isNotEmpty) {
    parts[0] += ' رقم ${'$number'.trim()}';
  }
  final supplier = '${d['supplier_name'] ?? ''}'.trim();
  final customer = '${d['customer_name'] ?? ''}'.trim();
  if (supplier.isNotEmpty) {
    parts.add('المورد: $supplier');
  } else if (customer.isNotEmpty) {
    parts.add('العميل: $customer');
  }
  return parts.join(' · ');
}

/// Date, then the item count when the document has lines.
String documentSubtitle(Json d, String Function(num minor) money) {
  final parts = <String>[];
  final date = friendlyDate(d['invoice_date'] ?? d['sale_date'] ?? d['at']);
  if (date.isNotEmpty) parts.add(date);
  final lines = d['lines'];
  if (lines is List && lines.isNotEmpty) {
    parts.add(lines.length == 1 ? 'صنف واحد' : '${lines.length} أصناف');
  }
  parts.add(money(d['total_minor'] as num? ?? d['balance_minor'] as num? ?? 0));
  return parts.join(' · ');
}
