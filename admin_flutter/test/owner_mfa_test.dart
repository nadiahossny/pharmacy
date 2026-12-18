import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/core/session_controller.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('owner MFA refusal is recognised and is not a lost session', () {
    const mfa = PostgrestException(
      message: 'Owner authenticator verification required',
      code: '42501',
    );
    const revoked = PostgrestException(
      message: 'Device is revoked or proof is invalid',
      code: '42501',
    );
    expect(isOwnerMfaError(mfa), isTrue);
    expect(isOwnerMfaError(revoked), isFalse);
    expect(isOwnerMfaError(StateError('x')), isFalse);
    expect(syncIssueText(mfa), contains('تأكيد حساب المدير'));
  });
}
