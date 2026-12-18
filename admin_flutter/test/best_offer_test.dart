import 'package:flutter_test/flutter_test.dart';
import 'package:admin_flutter/data/offer_matcher.dart';

void main() {
  test('shortage item gets the cheapest effective offer across suppliers', () {
    double net(double price, String bonus) =>
        OfferMatcher.effectiveNet(net: price, bonus: bonus) ?? price;
    final offers = [
      OfferValue(id: '1', name: 'AUGMENTIN 1 GM 14 TAB', supplier: 'ابن سينا',
          discount: 12, netPrice: 92, effectiveNet: net(92, '')),
      OfferValue(id: '2', name: 'Augmentin 1g 14 tab.', supplier: 'فارما أوفرسيز',
          discount: 10, netPrice: 94.5, bonusOffer: '10+1',
          effectiveNet: net(94.5, '10+1')),
      OfferValue(id: '3', name: 'AUGMENTIN 625MG 14 TAB', supplier: 'مالتي فارما',
          discount: 30, netPrice: 50, effectiveNet: net(50, '')),
      OfferValue(id: '4', name: 'BRUFEN 400 30 TAB', supplier: 'ابن سينا',
          discount: 20, netPrice: 30, effectiveNet: net(30, '')),
    ];
    final m = OfferMatcher.match(
      [const NawakesTarget(id: 't', name: 'AUGMENTIN 1G 14TAB')],
      offers,
    ).single;
    expect(m.offers.map((o) => o.id), containsAll(['1', '2']));
    expect(m.offers.map((o) => o.id), isNot(contains('3')),
        reason: 'different strength must not match');
    expect(m.offers.map((o) => o.id), isNot(contains('4')));
    // 10+1 on 94.5 → 85.9 per unit, cheaper than 92 flat.
    expect(m.winner!.id, '2');
  });
}
