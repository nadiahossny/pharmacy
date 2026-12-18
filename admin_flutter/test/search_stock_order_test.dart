import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/catalog_search.dart';

void main() {
  group('CatalogSearch stock tiers', () {
    final search = CatalogSearch([
      {'id': 'a', 'name': 'Panadol', 'barcode': '1111111'},
      {'id': 'b', 'name': 'Panadol Extra', 'barcode': '2222222'},
      {'id': 'c', 'name': 'Panadol Cold', 'barcode': '3333333'},
      {'id': 'd', 'name': 'Brufen', 'barcode': '4444444'},
    ]);
    // b, d in stock; a zero stock; c expired only.
    int tier(String id) => switch (id) {
      'b' || 'd' => 0,
      'a' => 1,
      _ => 2,
    };

    test('in-stock items come first, zero stock still listed', () {
      expect(search.search('panadol', tier: tier), ['b', 'a', 'c']);
    });

    test('empty query lists in-stock first, keeping catalog order', () {
      expect(search.search('', tier: tier), ['b', 'd', 'a', 'c']);
      expect(search.search('', tier: tier, limit: 3), ['b', 'd', 'a']);
    });

    test('exact barcode match stays on top whatever its stock', () {
      expect(search.search('1111111', tier: tier).first, 'a');
    });

    test('without tier the old relevance order is kept', () {
      expect(search.search('panadol'), ['a', 'c', 'b']);
    });
  });
}
