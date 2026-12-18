import 'ledger.dart';

String searchText(String value) => normalize(value)
    .replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '')
    .replaceAll('ـ', '')
    .replaceAll('ة', 'ه')
    .replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x660}');

/// Built once per catalog refresh; no nested product lookup on each keystroke.
class CatalogSearch {
  final List<_SearchEntry> _entries;
  CatalogSearch(Iterable<Json> products)
    : _entries = products.map(_SearchEntry.new).toList();

  /// [tier] puts items in groups shown in order (0 first), e.g. in stock,
  /// then zero stock, then expired only. An exact barcode/code match always
  /// stays on top, whatever its tier.
  List<String> search(
    String query, {
    int? limit,
    int Function(String id)? tier,
  }) {
    final q = searchText(query).trim();
    if (q.isEmpty) {
      if (tier == null) {
        return _entries
            .take(limit ?? _entries.length)
            .map((e) => e.id)
            .toList();
      }
      // Stable bucket pass keeps the catalog order inside each tier.
      final buckets = <int, List<String>>{};
      for (final e in _entries) {
        buckets.putIfAbsent(tier(e.id), () => []).add(e.id);
      }
      final keys = buckets.keys.toList()..sort();
      return keys
          .expand((k) => buckets[k]!)
          .take(limit ?? _entries.length)
          .toList();
    }
    final tokens = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    // USB HID scanners send the barcode as one burst; printed barcodes in
    // PharmaFly exports sometimes carry spaces ("62250003885 6 7").
    final compact = q.replaceAll(RegExp(r'\s+'), '');
    final matches = <(_SearchEntry, int)>[];
    for (final e in _entries) {
      if (!tokens.every(e.text.contains) && !e.codes.contains(compact)) {
        continue;
      }
      final rank = e.codes.contains(q) || e.codes.contains(compact)
          ? 0
          : e.names.contains(q)
          ? 1
          : e.names.any((n) => n.startsWith(q))
          ? 2
          : 3;
      matches.add((e, rank));
    }
    final tiers = tier == null
        ? null
        : {for (final m in matches) m.$1.id: m.$2 == 0 ? -1 : tier(m.$1.id)};
    matches.sort((a, b) {
      if (tiers != null) {
        final t = tiers[a.$1.id]!.compareTo(tiers[b.$1.id]!);
        if (t != 0) return t;
      }
      final order = a.$2.compareTo(b.$2);
      return order != 0 ? order : a.$1.name.compareTo(b.$1.name);
    });
    return matches.take(limit ?? matches.length).map((e) => e.$1.id).toList();
  }
}

extension CatalogExactCode on CatalogSearch {
  /// Ids whose barcode / code equals [query] exactly (spaces ignored).
  /// Digit-only codes also match with or without leading zeros, so a
  /// scanner sending UPC-A (12 digits) finds the EAN-13 "0…" and back.
  List<String> exactCodes(String query) {
    final q = searchText(query).replaceAll(RegExp(r'\s+'), '');
    if (q.isEmpty) return const [];
    final digits = RegExp(r'^\d+$');
    final key = q.replaceFirst(RegExp(r'^0+'), '');
    final padded = digits.hasMatch(q) && key.length >= 6;
    // Exact hits first, then the same code with / without leading zeros, so
    // every item sharing the barcode is found (picker when more than one).
    final hits = <String>{
      for (final e in _entries)
        if (e.codes.contains(q)) e.id,
      if (padded)
        for (final e in _entries)
          if (e.codes.any(
            (c) => digits.hasMatch(c) && c.replaceFirst(RegExp(r'^0+'), '') == key,
          ))
            e.id,
    };
    return hits.toList();
  }
}

class _SearchEntry {
  final String id, name, text;
  final List<String> names, codes;
  _SearchEntry(Json p)
    : id = '${p['id']}',
      name = searchText('${p['name'] ?? ''}'),
      names = [
        searchText('${p['name'] ?? ''}'),
        searchText('${p['name_ar'] ?? ''}'),
      ],
      codes =
          [
                '${p['barcode'] ?? ''}',
                '${p['source_id'] ?? ''}',
                '${p['id']}',
                // Only barcode-like aliases (one token with digits) count as codes;
                // name aliases stay ranked below the product's own name.
                ...(p['aliases'] as List? ?? [])
                    .map((a) => searchText('$a').trim())
                    .where(
                      (a) => RegExp(r'^\S*\d\S*$').hasMatch(a) && a.length >= 6,
                    ),
              ]
              .map((c) => searchText(c).trim())
              .expand((c) => {c, c.replaceAll(RegExp(r'\s+'), '')})
              .where((c) => c.isNotEmpty)
              .toList(),
      text = searchText(
        [
          p['name'],
          p['name_ar'],
          p['generic_name'],
          p['strength'],
          p['dosage_form'],
          p['barcode'],
          p['source_id'],
          p['id'],
          ...(p['aliases'] as List? ?? []),
        ].where((e) => e != null).join(' '),
      );
}

/// Active products whose barcode / code equals [query] (leading zeros and
/// spaces tolerated). Several items may legitimately share one barcode, so
/// callers show a picker when this returns more than one product.
List<Product> activeBarcodeMatches(Iterable<Product> products, String query) {
  final list = products.where((p) => p.data['is_active'] != false).toList();
  final byId = {for (final p in list) p.id: p};
  return CatalogSearch(list.map((p) => p.data))
      .exactCodes(query)
      .map((id) => byId[id])
      .whereType<Product>()
      .toList();
}
