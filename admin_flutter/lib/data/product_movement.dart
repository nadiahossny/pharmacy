import 'dart:math';
import 'ledger.dart';

class ProductMovement {
  static List<Json> rows(
    Product product,
    List<Json> documents, {
    DateTime? from,
    DateTime? until,
  }) {
    final byId = {for (final d in documents) d['id']: d};
    final events = <Json>[];
    for (var sequence = 0; sequence < documents.length; sequence++) {
      final d = documents[sequence];
      final type = d['type'];
      var delta = 0, physicalDelta = 0, unrecorded = 0, relevant = false;
      if (type == 'sale' || type == 'purchase') {
        for (final rawLine in (d['lines'] as List? ?? const [])) {
          if (rawLine is! Map) continue;
          final l = Map<String, dynamic>.from(rawLine);
          if (l['product_id'] != product.id || l['manual'] == true) continue;
          relevant = true;
          if (type == 'sale') {
            final sold = (l['quantity'] as int) * (l['unit_size'] as int);
            delta -= sold;
            var lineUnrecorded = 0;
            for (final rawAlloc in (l['allocations'] as List? ?? const [])) {
              if (rawAlloc is Map &&
                  rawAlloc['batch_id'] == unrecordedStockBatch) {
                lineUnrecorded += (rawAlloc['quantity'] as num?)?.toInt() ?? 0;
              }
            }
            unrecorded += lineUnrecorded;
            physicalDelta -= max(0, sold - lineUnrecorded);
          } else {
            final bought = l['base_quantity'] as int;
            delta += bought;
            physicalDelta += bought;
          }
        }
      } else if (type == 'stock_receipt' && d['product_id'] == product.id) {
        relevant = true;
        delta = (d['quantity'] as int) * (d['unit_size'] as int);
        physicalDelta = delta;
      } else if ((type == 'stock_adjustment' || type == 'adjustment') &&
          d['product_id'] == product.id) {
        relevant = true;
        delta = (d['counted_quantity'] as int) - (d['before_quantity'] as int);
        physicalDelta = delta;
      } else if (type == 'customer_return' || type == 'supplier_return') {
        final original = byId[d['original_id']];
        final lines = original?['lines'] as List? ?? [];
        final index = d['line_index'] as int? ?? -1;
        if (index >= 0 &&
            index < lines.length &&
            lines[index]['product_id'] == product.id &&
            lines[index]['manual'] != true) {
          relevant = true;
          final qty = d['quantity'] as int;
          if (type == 'supplier_return') {
            delta = -qty;
            physicalDelta = -qty;
          } else if (d['saleable'] == true) {
            delta = qty;
            final allocs = (lines[index]['allocations'] as List? ?? const []);
            if (allocs.isEmpty) {
              physicalDelta = qty;
            } else {
              var skip = d['prior_quantity'] as int? ?? 0;
              var left = qty;
              var restored = 0;
              for (final rawAlloc in allocs) {
                if (rawAlloc is! Map) continue;
                final size = (rawAlloc['quantity'] as num?)?.toInt() ?? 0;
                final ignored = min(skip, size);
                skip -= ignored;
                final take = min(left, size - ignored);
                if (take <= 0) continue;
                left -= take;
                if (rawAlloc['batch_id'] != unrecordedStockBatch) {
                  restored += take;
                } else {
                  unrecorded += take;
                }
              }
              physicalDelta = restored;
            }
          } else {
            delta = 0;
            physicalDelta = 0;
          }
        }
      }
      if (relevant) {
        events.add({
          'id': d['id'],
          'at': d['at'],
          'type': type,
          'delta': delta,
          'physical_delta': physicalDelta,
          'unrecorded': unrecorded,
          'sequence': sequence,
          'document': d,
        });
      }
    }
    events.sort((a, b) {
      final order = '${a['at']}'.compareTo('${b['at']}');
      return order == 0
          ? (a['sequence'] as int).compareTo(b['sequence'] as int)
          : order;
    });
    // Explicitly labelled reconciliation anchor, not invented historical sales.
    var balance =
        product.stock -
        events.fold<int>(0, (n, e) => n + (e['physical_delta'] as int));
    final result = <Json>[];
    for (final e in events) {
      final before = balance;
      balance += e['physical_delta'] as int;
      final at = DateTime.tryParse('${e['at']}')?.toLocal();
      if (at == null ||
          (from != null && at.isBefore(from)) ||
          (until != null && !at.isBefore(until))) {
        continue;
      }
      result.add({
        ...e,
        'before': before,
        'balance': balance,
        'in': (e['delta'] as int) > 0 ? e['delta'] : 0,
        'out': (e['delta'] as int) < 0 ? -(e['delta'] as int) : 0,
      });
    }
    return result;
  }

  static String label(String type, bool ar) =>
      (ar
          ? {
              'sale': 'بيع',
              'purchase': 'استلام مشتريات',
              'stock_receipt': 'إضافة بضاعة',
              'customer_return': 'مرتجع عميل',
              'supplier_return': 'مرتجع مورد',
              'stock_adjustment': 'تسوية جرد',
              'adjustment': 'تسوية جرد',
            }
          : {
              'sale': 'Sale',
              'purchase': 'Purchase receipt',
              'stock_receipt': 'Stock receipt',
              'customer_return': 'Customer return',
              'supplier_return': 'Supplier return',
              'stock_adjustment': 'Stock count',
              'adjustment': 'Stock count',
            })[type] ??
      type;
}
