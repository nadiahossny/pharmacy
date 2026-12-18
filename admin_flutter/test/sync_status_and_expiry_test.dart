import 'dart:async';
import 'dart:io';

import 'package:admin_flutter/data/pharmacy_rules.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:admin_flutter/models/medicine_model.dart';
import 'package:admin_flutter/views/inventory_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('only real connection failures count as offline', () {
    expect(isConnectionError(const SocketException('Failed host lookup')), isTrue);
    expect(isConnectionError(TimeoutException('slow')), isTrue);
    expect(
      isConnectionError(
        StateError('Resolve the earliest synchronization conflict first.'),
      ),
      isFalse,
    );
    expect(
      isConnectionError(const PostgrestException(message: 'Unsupported command', code: '23514')),
      isFalse,
    );
    expect(
      syncIssueText(const PostgrestException(message: 'Unsupported command')),
      'السيرفر مش فاهم الحركة دي. حدّث قاعدة البيانات.',
    );
    expect(syncIssueText(StateError('Boom')), 'السيرفر رفض الحركة (Boom)');
    expect(syncIssueText(StateError('مفيش رصيد')), 'مفيش رصيد');
  });

  test('expiry input accepts month or full date', () {
    expect(expiryInputToIso('2027-08'), '2027-08-31');
    expect(expiryInputToIso('2028/2'), '2028-02-29');
    expect(expiryInputToIso('2027-08-15'), '2027-08-15');
    expect(expiryInputToIso('2027-13'), isNull);
    expect(expiryInputToIso('2027-02-30'), isNull);
    expect(expiryInputToIso('soon'), isNull);
  });

  // Policy (Dec 2026): undated stock counts as sellable and is only flagged
  // "صلاحية غير محددة" for review.
  test('undated stock is sellable and flagged for review, not out of stock', () {
    final m = MedicineModel.fromJson({
      'id': 'x',
      'name': 'X',
      'stock_quantity': 12,
      'undated_quantity': 12,
      'min_stock_alert': 2,
    });
    expect(m.needsExpiryDate, isTrue);
    expect(m.isOutOfStock, isFalse);
    expect(m.saleStatus.hardBlocked, isFalse);
    expect(m.stockStatusLabel, 'متاح');
    final empty = MedicineModel.fromJson({'id': 'y', 'name': 'Y'});
    expect(empty.needsExpiryDate, isFalse);
    expect(empty.stockStatusLabel, 'الرصيد مسجل صفر بالمخزن');
  });
}
