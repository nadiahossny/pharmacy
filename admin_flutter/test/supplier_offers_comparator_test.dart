import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/offer_matcher.dart';
import 'package:admin_flutter/services/xlsx_writer.dart';
import 'package:archive/archive.dart';
import 'dart:convert';
import 'dart:io';

void main() {
  group('Supplier offer comparison', () {
    test('parses bonus offers with Eastern Arabic numerals', () {
      expect(OfferMatcher.parseBonus('10+1'), (10, 1));
      expect(OfferMatcher.parseBonus('١٠+١'), (10, 1));
      expect(OfferMatcher.parseBonus('5 علب + 1'), (5, 1));
    });

    test('calculates effective net after bonus', () {
      expect(
        OfferMatcher.effectiveNet(net: 90, bonus: '10+1'),
        closeTo(81.82, .01),
      );
      expect(OfferMatcher.effectiveNet(publicPrice: 100, discount: 20), 80);
    });

    test('matches Arabic and abbreviated Latin product names', () {
      expect(
        OfferMatcher.namesMatch('Panadol Ex', 'PANADOL EXTRA 24TAB'),
        isTrue,
      );
      expect(OfferMatcher.namesMatch('بنادول اكسترا', 'Panadol Extra'), isTrue);
    });

    test('does not auto-match different strengths or pack sizes', () {
      expect(OfferMatcher.namesMatch('AMOXIL 1G', 'AMOXIL 500MG'), isFalse);
      expect(
        OfferMatcher.namesMatch('PANADOL EXTRA 24TAB', 'PANADOL EXTRA 48TAB'),
        isFalse,
      );
    });

    test('writes a valid RTL worksheet with Arabic strings', () {
      final archive = ZipDecoder().decodeBytes(
        XlsxWriter.write([
          ['اسم الصنف'],
          ['بنادول'],
        ], rightToLeft: true),
      );
      final sheet = archive.findFile('xl/worksheets/sheet1.xml')!;
      final xml = utf8.decode(sheet.content as List<int>);
      expect(xml, contains('rightToLeft="1"'));
      expect(xml, contains('بنادول'));
    });

    test('migration contains ledger projection and offer history RPC', () {
      final sql = File(
        '../supabase/migrations/20261205000000_supplier_offers_comparator.sql',
      ).readAsStringSync();
      expect(sql, contains('supplier_offer_history'));
      expect(sql, contains("op <> 'supplier_offers'"));
      expect(sql, contains('pharmacy_offer_history'));
      expect(sql, contains("interval '90 days'"));
    });
  });
}
