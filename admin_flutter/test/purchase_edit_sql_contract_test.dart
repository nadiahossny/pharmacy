// Contract checks on the purchase_edit migration text (the SQL itself is run
// on a local Postgres via supabase/tests/purchase_edit_sim*.sql).
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('purchase_edit migration is idempotent, CRLF and keeps every guard', () {
    final file = File(
      '../supabase/migrations/20261217000000_purchase_edit_and_void.sql',
    );
    expect(file.existsSync(), isTrue);
    final raw = file.readAsStringSync();
    expect(raw.contains('\r\n'), isTrue, reason: 'migrations stay CRLF');
    expect(raw.replaceAll('\r\n', '').contains('\n'), isFalse);
    final sql = raw.replaceAll('\r\n', '\n');
    for (final must in [
      'drop constraint if exists medicines_barcode_key',
      'create or replace function pharmacy_private.apply_purchase_edit',
      "if p_command->>'operation' = 'purchase_edit' then",
      'pharmacy_private.apply_core(v_rebased)',
      "m.role <> 'owner'",
      'not d.counter',
      'Purchase invoice cannot be saved empty',
      'Cannot remove item: units already sold or returned',
      'Quantity below units already sold or returned',
      'Invoice has supplier returns: lines cannot be removed',
      'Invoice has payments or returns: cannot cancel',
      'Invoice total below paid and returned amounts',
      'Supplier invoice already posted',
      "revoke all on function pharmacy_private.apply_purchase_edit(jsonb) from public, anon, authenticated",
      'grant execute on function pharmacy_private.apply(jsonb) to authenticated',
    ]) {
      expect(sql, contains(must), reason: must);
    }
    // The command-id idempotency check runs before routing.
    expect(sql.indexOf('Command ID reused'),
        lessThan(sql.indexOf("= 'purchase_edit' then")));
  });
}
