import 'dart:async';
import 'dart:convert';
import '../core/supabase_service.dart';

class GeminiVisionClient {
  static Future<Map<String, dynamic>> invokeVision(
    String function,
    Map<String, dynamic> payload, {
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? edgeOverride,
  }) async {
    if (edgeOverride != null) {
      return edgeOverride(payload).timeout(const Duration(seconds: 45));
    }
    final client = SupabaseService.instance.client;
    if (client == null || client.auth.currentUser == null) {
      throw StateError(
        'Connect to the internet and sign in to analyze screenshots.',
      );
    }
    for (var attempt = 0; ; attempt++) {
      try {
        final response = await client.functions
            .invoke(function, body: payload)
            .timeout(const Duration(seconds: 45));
        if (response.status >= 200 && response.status < 300) {
          final data = response.data;
          return data is String
              ? Map<String, dynamic>.from(jsonDecode(data) as Map)
              : Map<String, dynamic>.from(data as Map);
        }
        if (attempt == 0 &&
            (response.status == 429 || response.status >= 500)) {
          await Future<void>.delayed(const Duration(milliseconds: 600));
          continue;
        }
        final error = response.data is Map
            ? (response.data as Map)['error']
            : null;
        throw StateError(
          '$error'.trim().isEmpty || error == null
              ? 'Screenshot analysis failed (${response.status}).'
              : '$error',
        );
      } on TimeoutException {
        if (attempt == 0) continue;
        throw StateError(
          'Screenshot analysis timed out. Try again or use a spreadsheet.',
        );
      } catch (e) {
        if (attempt == 0 && e.toString().contains('SocketException')) {
          await Future<void>.delayed(const Duration(milliseconds: 600));
          continue;
        }
        rethrow;
      }
    }
  }
}
