import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/catalog_search.dart';

void main() {
  final search = CatalogSearch([
    {'id': 'a', 'name': 'Panadol', 'barcode': '0012345678905'},
    {'id': 'b', 'name': 'Brufen', 'barcode': '6221025012345'},
    {'id': 'c', 'name': 'Concor', 'barcode': '6221025012345999'},
    {'id': 'd', 'name': 'Code 4521', 'source_id': '4521'},
  ]);

  test('exact EAN-13 hit, not a longer code that contains it', () {
    expect(search.exactCodes('6221025012345'), ['b']);
  });
  test('UPC-A (12 digits) finds the EAN-13 with a leading zero', () {
    expect(search.exactCodes('012345678905'), ['a']);
    expect(search.exactCodes('12345678905'), ['a']);
  });
  test('scanner spaces and Arabic digits are ignored', () {
    expect(search.exactCodes(' 6221025 012345 '), ['b']);
    expect(search.exactCodes('٦٢٢١٠٢٥٠١٢٣٤٥'), ['b']);
  });
  test('unknown barcode returns nothing (no random product added)', () {
    expect(search.exactCodes('6229999999999'), isEmpty);
    expect(search.exactCodes(''), isEmpty);
  });
  test('short codes are not zero-normalised', () {
    expect(search.exactCodes('4521'), ['d']);
    expect(search.exactCodes('04521'), isEmpty);
  });
}
