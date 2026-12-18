import 'ledger.dart';

class OfferValue {
  final String id, name, supplier, bonusOffer;
  final String? productId;
  final double? discount, netPrice, publicPrice;
  final double effectiveNet;
  const OfferValue({
    required this.id,
    required this.name,
    required this.supplier,
    this.bonusOffer = '',
    this.productId,
    this.discount,
    this.netPrice,
    this.publicPrice,
    required this.effectiveNet,
  });
}

class NawakesTarget {
  final String id, name;
  final int quantity;
  final String? productId;
  const NawakesTarget({
    required this.id,
    required this.name,
    this.quantity = 1,
    this.productId,
  });
}

class OfferMatch {
  final NawakesTarget target;
  final List<OfferValue> offers;
  final OfferValue? winner;
  const OfferMatch(this.target, this.offers, this.winner);
}

class OfferMatcher {
  static (int, int) parseBonus(String value) {
    final digits = value
        .replaceAllMapped(
          RegExp('[٠-٩]'),
          (m) => '${m[0]!.codeUnitAt(0) - 0x660}',
        )
        .replaceAllMapped(
          RegExp('[۰-۹]'),
          (m) => '${m[0]!.codeUnitAt(0) - 0x6f0}',
        );
    final m = RegExp(r'(\d+)\s*(?:\+|عليها|على)\s*(\d+)').firstMatch(digits);
    if (m != null) return (int.parse(m[1]!), int.parse(m[2]!));
    final text = RegExp(
      r'(\d+)\s*(?:علب|عبوات|pcs?)\s*\+\s*(\d+)',
    ).firstMatch(digits);
    return text == null ? (1, 0) : (int.parse(text[1]!), int.parse(text[2]!));
  }

  static double? effectiveNet({
    double? net,
    double? publicPrice,
    double? discount,
    String bonus = '',
  }) {
    final base =
        net ??
        (publicPrice != null && discount != null
            ? publicPrice * (1 - discount / 100)
            : null);
    if (base == null) return null;
    final (q, b) = parseBonus(bonus);
    return base * q / (q + b);
  }

  static String normalizeName(String value) => normalize(value)
      // "1G" and "1 GM" are the same strength: split digits from units first.
      .replaceAllMapped(
        RegExp(r'(\d)([a-z\u0600-\u06ff])'),
        (m) => '${m[1]} ${m[2]}',
      )
      .replaceAll(RegExp(r'\b\d+\s*(?:tabs?|tablets?|caps?|ق)\b'), ' ')
      .replaceAll(
        RegExp(
          r'\b(mg|mcg|g|gm|gms|gram|grams|ml|tab|tabs|tablet|tablets|cap|caps|pack|ق|قرص|علبة)\b',
        ),
        ' ',
      )
      .replaceAll(RegExp(r'[^a-z0-9\u0600-\u06ff]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  static String latinizeArabic(String value) {
    const map = <String, String>{
      'ا': 'a',
      'أ': 'a',
      'إ': 'e',
      'آ': 'a',
      'ب': 'b',
      'ت': 't',
      'ث': 'th',
      'ج': 'g',
      'ح': 'h',
      'خ': 'kh',
      'د': 'd',
      'ذ': 'z',
      'ر': 'r',
      'ز': 'z',
      'س': 's',
      'ش': 'sh',
      'ص': 's',
      'ض': 'd',
      'ط': 't',
      'ظ': 'z',
      'ع': 'a',
      'غ': 'gh',
      'ف': 'f',
      'ق': 'q',
      'ك': 'k',
      'ل': 'l',
      'م': 'm',
      'ن': 'n',
      'ه': 'h',
      'و': 'o',
      'ي': 'i',
      'ى': 'a',
      'ة': 'a',
    };
    return value.split('').map((c) => map[c] ?? c).join('');
  }

  static bool namesMatch(String left, String right) {
    final strength = RegExp(
      r'(\d+(?:\.\d+)?)\s*(mg|mcg|g|ml|%)',
      caseSensitive: false,
    );
    final leftStrength = strength.firstMatch(left.toLowerCase());
    final rightStrength = strength.firstMatch(right.toLowerCase());
    if (leftStrength != null &&
        rightStrength != null &&
        '${leftStrength[1]}${leftStrength[2]}' !=
            '${rightStrength[1]}${rightStrength[2]}') {
      return false;
    }
    final pack = RegExp(
      r'(\d+)\s*(tab(?:lets?)?|caps?|ق)',
      caseSensitive: false,
    );
    final leftPack = pack.firstMatch(left.toLowerCase());
    final rightPack = pack.firstMatch(right.toLowerCase());
    if (leftPack != null && rightPack != null && leftPack[1] != rightPack[1]) {
      return false;
    }
    String phonetic(String value) => normalizeName(latinizeArabic(value))
        .replaceAll(RegExp(r'\bex\b'), 'extra')
        .replaceAll('x', 'ks')
        .replaceAll('p', 'b')
        .replaceAll(RegExp(r'[aeiou]'), '');
    final a = phonetic(left).split(' ');
    final b = phonetic(right).split(' ');
    final aa = a.where((x) => x.length >= 2).toList();
    final bb = b.where((x) => x.length >= 2).toList();
    if (aa.isEmpty || bb.isEmpty) return false;
    return aa.every(
          (token) => bb.any(
            (other) =>
                other == token ||
                token.startsWith(other) ||
                other.startsWith(token),
          ),
        ) &&
        bb.every(
          (token) => aa.any(
            (other) =>
                other == token ||
                token.startsWith(other) ||
                other.startsWith(token),
          ),
        );
  }

  static List<OfferMatch> match(
    List<NawakesTarget> targets,
    List<OfferValue> offers,
  ) => targets.map((target) {
    final matches = offers
        .where(
          (offer) =>
              (target.productId != null &&
                  target.productId == offer.productId) ||
              namesMatch(offer.name, target.name),
        )
        .toList();
    matches.sort((a, b) {
      final aHasPrice = a.effectiveNet.isFinite;
      final bHasPrice = b.effectiveNet.isFinite;
      if (aHasPrice && bHasPrice) {
        return a.effectiveNet.compareTo(b.effectiveNet);
      }
      if (aHasPrice != bHasPrice) return aHasPrice ? -1 : 1;
      final discount = (b.discount ?? -1).compareTo(a.discount ?? -1);
      return discount != 0
          ? discount
          : a.effectiveNet.compareTo(b.effectiveNet);
    });
    return OfferMatch(target, matches, matches.isEmpty ? null : matches.first);
  }).toList();
}

List<NawakesTarget> currentNawakes(List<Json> drafts) => drafts
    .where(
      (d) =>
          d['type'] == 'shortage_request' &&
          d['fulfilled'] != true &&
          ((d['requested'] as num?) ?? 0) > 0,
    )
    .map(
      (d) => NawakesTarget(
        id: '${d['id']}',
        name: '${d['name']}',
        quantity: ((d['requested'] as num?) ?? 1).round(),
        productId: d['product_id'] as String?,
      ),
    )
    .toList();

String normalizeOfferText(String value) => OfferMatcher.normalizeName(value);
