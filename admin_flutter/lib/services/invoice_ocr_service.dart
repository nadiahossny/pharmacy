import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import '../core/supabase_service.dart';
import 'smart_invoice_parser.dart';

class InvoiceOcrService {
  /// Prepares an image for OCR in a background isolate by downscaling huge
  /// camera photos (longest edge > 2000px or > 1.4 MB) to crisp JPEG.
  static Future<({Uint8List bytes, String mimeType})> prepareImageForOcr(
    String fileName,
    Uint8List rawBytes,
  ) async {
    if (rawBytes.isEmpty) {
      throw ArgumentError('الصورة اللي اخترتها فاضية.');
    }
    if (rawBytes.length > 15 * 1024 * 1024) {
      throw ArgumentError(
        'حجم الصورة كبير جداً (أكبر من 15 ميجابايت). صوّر الفاتورة من قريب أو قص الحواف الأول.',
      );
    }
    final fallbackMime = _inferMimeType(fileName, rawBytes);
    if (rawBytes.length <= 900 * 1024) {
      return (bytes: rawBytes, mimeType: fallbackMime);
    }
    final processed = await Isolate.run<Uint8List?>(() {
      final decoded = img.decodeImage(rawBytes);
      if (decoded == null) return null;
      if (decoded.width <= 2000 &&
          decoded.height <= 2000 &&
          rawBytes.length <= 1400 * 1024) {
        return null;
      }
      final resized = (decoded.width > 2000 || decoded.height > 2000)
          ? (decoded.width >= decoded.height
                ? img.copyResize(decoded, width: 2000)
                : img.copyResize(decoded, height: 2000))
          : decoded;
      return Uint8List.fromList(img.encodeJpg(resized, quality: 88));
    });
    if (processed != null) {
      return (bytes: processed, mimeType: 'image/jpeg');
    }
    return (bytes: rawBytes, mimeType: fallbackMime);
  }

  /// Sends a scanned vendor receipt or Nawakes photo to the Supabase Edge Function
  /// `parse-invoice` (powered by Gemini 2.5 Flash with strict Egyptian pharmacy JSON schema).
  static Future<ParsedInvoiceDocument> parseInvoiceImage({
    required String fileName,
    required Uint8List bytes,
    required SmartImportMode mode,
    String vendorHint = '',
    Future<Map<String, dynamic>> Function(Map<String, dynamic> payload)?
        edgeOverride,
  }) async {
    final prepared = await prepareImageForOcr(fileName, bytes);
    final payload = <String, dynamic>{
      'imageBase64': base64Encode(prepared.bytes),
      'mimeType': prepared.mimeType,
      'mode': mode == SmartImportMode.nawakes ? 'nawakes' : 'vendor_invoice',
      if (vendorHint.trim().isNotEmpty) 'vendorHint': vendorHint.trim(),
    };

    late final Map<String, dynamic> responseJson;
    if (edgeOverride != null) {
      responseJson = await edgeOverride(payload);
    } else {
      final client = SupabaseService.instance.client;
      if (client == null || client.auth.currentUser == null) {
        throw StateError(
          'قراءة الصور بالذكاء الاصطناعي محتاجة اتصال بالإنترنت وحساب مفعّل. '
          'لو النت فاصل، ارفع شيت Excel أو CSV أو الصق الجدول (Ctrl+V).',
        );
      }
      try {
        final res = await client.functions.invoke('parse-invoice', body: payload);
        if (res.status < 200 || res.status >= 300) {
          final rawErr = res.data is Map
              ? '${(res.data as Map)['error'] ?? ''}'
              : '';
          if (rawErr.contains('GEMINI_API_KEY')) {
            throw StateError(
              'خدمة قراءة الصور غير مفعلة على السيرفر حالياً (مفتاح الذكاء الاصطناعي ناقص). '
              'استخدم رفع Excel / CSV أو لصق الجدول (Ctrl+V).',
            );
          }
          throw StateError(
            'خدمة قراءة الصور رجعت خطأ (${res.status}). جرّب صورة أوضح أو ارفع شيت Excel / CSV.',
          );
        }
        responseJson = res.data is String
            ? Map<String, dynamic>.from(jsonDecode(res.data as String) as Map)
            : Map<String, dynamic>.from(res.data as Map);
      } catch (e) {
        if (e is StateError || e is ArgumentError) rethrow;
        throw StateError(
          'تعذر تحليل الصورة حالياً (تأكد من الاتصال بالإنترنت). تقدر ترفع شيت Excel / CSV أو تلصق الجدول (Ctrl+V).',
        );
      }
    }

    return fromVisionJson(
      fileName: fileName,
      rawBytes: prepared.bytes,
      json: responseJson,
    );
  }

  static ParsedInvoiceDocument fromVisionJson({
    required String fileName,
    required Uint8List rawBytes,
    required Map<String, dynamic> json,
  }) {
    final vendorRaw = '${json['vendor_name'] ?? ''}'.trim();
    final detectedVendor = EgyptianDistributors.canonicalize(vendorRaw);
    final detectedRef = '${json['invoice_reference'] ?? ''}'.trim();
    final detectedDate = '${json['invoice_date'] ?? ''}'.trim();
    final orientation =
        ((json['orientation_degrees'] as num?)?.toInt() ?? 0) % 360;

    final rawList = (json['rows'] as List? ?? const []);
    final rows = <ExtractedInvoiceRow>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = Map<String, dynamic>.from(rawList[i] as Map);
      final name = SmartInvoiceParser.cleanText('${item['item_name'] ?? ''}');
      if (name.isEmpty) continue;

      final qty = ((item['quantity'] as num?)?.toDouble() ?? 1.0);
      final bonus = ((item['bonus'] as num?)?.round() ?? 0);
      if (qty <= 0 && bonus <= 0) continue;

      final publicPrice = (item['public_price'] as num?)?.toDouble();
      final discountPct = (item['discount_pct'] as num?)?.toDouble();
      final netCost = (item['net_unit_cost'] as num?)?.toDouble();
      final expiry = SmartInvoiceParser.normalizeExpiryDisplay(
        '${item['expiry'] ?? ''}',
      );
      final batch = SmartInvoiceParser.cleanText(
        '${item['batch_number'] ?? ''}',
      );
      final code = SmartInvoiceParser.normalizeDigits('${item['code'] ?? ''}');
      final conf = FieldConfidence.fromJson(
        item['confidence'] is Map
            ? Map<String, dynamic>.from(item['confidence'] as Map)
            : null,
      );

      rows.add(
        ExtractedInvoiceRow(
          sourceRowNumber: i + 1,
          code: code,
          itemName: name,
          quantity: qty > 0 ? qty : 1.0,
          bonus: bonus < 0 ? 0 : bonus,
          publicPrice: publicPrice != null && publicPrice > 0
              ? publicPrice
              : null,
          discountPct: discountPct != null && discountPct >= 0
              ? discountPct
              : null,
          netUnitCost: netCost != null && netCost > 0 ? netCost : null,
          batchNumber: batch,
          expiry: expiry,
          vendor: detectedVendor,
          confidence: conf,
        ),
      );
    }

    return ParsedInvoiceDocument(
      fileName: fileName,
      sourceKind: SourceDocumentKind.image,
      rawBytes: rawBytes,
      ocrRows: rows,
      detectedVendor: detectedVendor,
      detectedReference: detectedRef,
      detectedDate: detectedDate,
      suggestedRotationDegrees: orientation,
    );
  }

  static String _inferMimeType(String fileName, Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  /// Reads clipboard content on Ctrl+V:
  /// 1. Tabular text (Excel / Google Sheets / WhatsApp Nawakes rows)
  /// 2. Copied image or file path on Windows Desktop
  static Future<({Uint8List? imageBytes, String? fileName, String? tableText})>
  readClipboardPayload() async {
    final textData = await Clipboard.getData(Clipboard.kTextPlain);
    final rawText = textData?.text?.trim() ?? '';
    if (rawText.isNotEmpty) {
      // Check if it's a local image/spreadsheet path copied in Explorer
      if (!kIsWeb &&
          !rawText.contains('\n') &&
          RegExp(
            r'\.(png|jpe?g|webp|xlsx?|csv)$',
            caseSensitive: false,
          ).hasMatch(rawText)) {
        final cleanedPath = rawText.replaceAll('"', '').trim();
        final f = File(cleanedPath);
        if (await f.exists()) {
          final bytes = await f.readAsBytes();
          final baseName = cleanedPath.split(RegExp(r'[\\/]')).last;
          return (imageBytes: bytes, fileName: baseName, tableText: null);
        }
      }
      return (imageBytes: null, fileName: null, tableText: rawText);
    }

    // On Windows desktop, check clipboard bitmap/image via PowerShell System.Windows.Forms.Clipboard
    if (!kIsWeb && Platform.isWindows) {
      try {
        final result = await Process.run('powershell', [
          '-NoProfile',
          '-NonInteractive',
          '-Sta',
          '-Command',
          r'''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if ([System.Windows.Forms.Clipboard]::ContainsImage()) {
  $img = [System.Windows.Forms.Clipboard]::GetImage()
  $ms = New-Object System.IO.MemoryStream
  $img.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  [Convert]::ToBase64String($ms.ToArray())
} elseif ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
  $files = [System.Windows.Forms.Clipboard]::GetFileDropList()
  if ($files.Count -gt 0) { "FILE:" + $files[0] }
}
''',
        ]);
        final out = (result.stdout as String).trim();
        if (out.startsWith('FILE:')) {
          final path = out.substring(5).trim();
          final f = File(path);
          if (await f.exists()) {
            return (
              imageBytes: await f.readAsBytes(),
              fileName: path.split(RegExp(r'[\\/]')).last,
              tableText: null,
            );
          }
        } else if (out.isNotEmpty) {
          final pngBytes = base64Decode(out);
          // Validate decoded image
          if (pngBytes.length > 16) {
            return (
              imageBytes: pngBytes,
              fileName: 'pasted-receipt.png',
              tableText: null,
            );
          }
        }
      } catch (_) {}
    }

    return (imageBytes: null, fileName: null, tableText: null);
  }

  /// Helper for rotating image bytes 90 degrees if needed for re-OCR.
  static Uint8List? rotateImage90(Uint8List bytes, int degreesClockwise) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    final rotated = img.copyRotate(decoded, angle: degreesClockwise);
    return Uint8List.fromList(img.encodeJpg(rotated, quality: 90));
  }
}
