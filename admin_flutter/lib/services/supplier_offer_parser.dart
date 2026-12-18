import 'dart:convert';
import 'dart:typed_data';
import '../data/offer_matcher.dart';
import 'gemini_vision_client.dart';

class ExtractedOffer {
  final String id, drugName, drugNameEn, supplier, sourceApp, bonusOffer;
  final double? discount, netPrice, publicPrice;
  final double confidence;
  const ExtractedOffer({
    required this.id,
    required this.drugName,
    this.drugNameEn = '',
    required this.supplier,
    this.sourceApp = '',
    this.discount,
    this.netPrice,
    this.publicPrice,
    this.bonusOffer = '',
    this.confidence = 0.5,
  });
  double? get effectiveNet => OfferMatcher.effectiveNet(
    net: netPrice,
    publicPrice: publicPrice,
    discount: discount,
    bonus: bonusOffer,
  );
  OfferValue get value => OfferValue(
    id: id,
    name: drugNameEn.isEmpty ? drugName : drugNameEn,
    supplier: supplier.isEmpty ? sourceApp : supplier,
    bonusOffer: bonusOffer,
    discount: discount,
    netPrice: netPrice,
    publicPrice: publicPrice,
    effectiveNet: effectiveNet ?? double.infinity,
  );
}

class OfferExtraction {
  final String sourceApp;
  final List<ExtractedOffer> offers;
  const OfferExtraction(this.sourceApp, this.offers);
}

class SupplierOfferParser {
  static String mime(String name) => name.toLowerCase().endsWith('.png')
      ? 'image/png'
      : name.toLowerCase().endsWith('.webp')
      ? 'image/webp'
      : 'image/jpeg';
  static Future<OfferExtraction> parseImage(
    String name,
    Uint8List bytes, {
    String sourceHint = '',
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? edgeOverride,
  }) async {
    if (bytes.isEmpty || bytes.length > 10 * 1024 * 1024) {
      throw ArgumentError('اختار صورة حجمها 10 ميجا أو أقل.');
    }
    final json = await GeminiVisionClient.invokeVision('parse-offers', {
      'imageBase64': base64Encode(bytes),
      'mimeType': mime(name),
      if (sourceHint.isNotEmpty) 'sourceHint': sourceHint,
    }, edgeOverride: edgeOverride);
    final source = '${json['source_app'] ?? sourceHint}';
    final offers = <ExtractedOffer>[];
    for (final raw in (json['offers'] as List? ?? const [])) {
      final row = Map<String, dynamic>.from(raw as Map);
      double? number(String key) => (row[key] as num?)?.toDouble();
      final drug = '${row['drug_name'] ?? ''}'.trim();
      if (drug.isEmpty) continue;
      offers.add(
        ExtractedOffer(
          id: '${DateTime.now().microsecondsSinceEpoch}-${offers.length}',
          drugName: drug,
          drugNameEn: '${row['drug_name_en'] ?? ''}',
          supplier: '${row['supplier_or_app_name'] ?? source}',
          sourceApp: source,
          discount: number('discount_percentage'),
          netPrice: number('net_price'),
          publicPrice: number('public_price'),
          bonusOffer: '${row['bonus_offer'] ?? ''}',
          confidence: number('confidence') ?? .5,
        ),
      );
    }
    return OfferExtraction(source, offers);
  }
}
