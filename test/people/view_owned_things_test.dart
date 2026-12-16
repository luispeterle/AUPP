// What was the main person's before anyone else came (the assets typed by
// hand, his wallets) shows only when he is in the view (made-up data).
import 'package:aupp/investments/asset-lots.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/people/view-wallets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Person ana;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    ana = await People.add('Ana');
    await AssetLots.save('BTC', [
      AssetLot(day: DateTime(2026, 1, 5), quantity: 0.01, cost: 500),
    ]);
  });

  test('his coins show for him and together', () async {
    for (final view in [People.mainId, null]) {
      await PersonView.set(view);
      expect(AssetLots.all.keys, ['BTC']);
      expect(AssetLots.coins.keys, ['BTC']);
    }
  });

  test('not in her view', () async {
    await PersonView.set(ana.id);
    expect(AssetLots.all, isEmpty);
    expect(AssetLots.coins, isEmpty);
  });

  test('saving in her view keeps his', () async {
    await PersonView.set(ana.id);
    await AssetLots.save('XMR', [
      AssetLot(day: DateTime(2026, 2, 1), quantity: 1, cost: 900),
    ]);
    await PersonView.set(People.mainId);
    expect(AssetLots.all.keys.toSet(), {'BTC', 'XMR'});
  });

  test('the portfolio money follows the view', () async {
    final wallets = [
      Wallet('Conta', id: 1, isDefault: true, balance: 100),
      Wallet('Reserva', id: 2, kind: WalletKind.emergency, balance: 300),
      Wallet('Para investir', id: 3, kind: WalletKind.toInvest, balance: 200),
      Wallet('Carteira de Ana', id: 4, isDefault: true, person: ana.id,
          balance: 800),
      Wallet('Para investir de Ana', id: 5, kind: WalletKind.toInvest,
          person: ana.id, balance: 5000),
    ];
    final mine = ViewWallets.portfolio(wallets, People.mainId);
    expect(mine.available, 200);
    expect(mine.reserve, 300);
    expect(mine.spending, 100);
    final hers = ViewWallets.portfolio(wallets, ana.id);
    expect(hers.available, 5000);
    expect(hers.reserve, 0);
    expect(hers.goals, 0);
    expect(hers.spending, 800);
  });
}
