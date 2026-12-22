// The wallets' totals of the person shown, or of everyone (made-up people).
import 'package:aupp/models/wallet.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/view-wallets.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Person ana;
  late List<Wallet> wallets;

  setUp(() async {
    final values = <String, Object>{
      // The Extrato's spending wallets, chosen by name.
      PreferencesKeys.totalWallets: ['Conta'],
    };
    SharedPreferences.setMockInitialValues(values);
    ServiceConfig.sharedPreferences = await SharedPreferences.getInstance();
    SpacePrefs.inMemoryForTesting(values);
    ana = await People.add('Ana');
    wallets = [
      Wallet('Conta', id: 1, isDefault: true, balance: 100),
      Wallet('Viagem', id: 2, balance: 50),
      Wallet('Para investir', id: 3, kind: WalletKind.toInvest, balance: 200),
      Wallet(
        'Carteira de Ana',
        id: 4,
        isDefault: true,
        person: ana.id,
        balance: 800,
      ),
      Wallet(
        'Para investir de Ana',
        id: 5,
        kind: WalletKind.toInvest,
        person: ana.id,
        balance: 5000,
      ),
    ];
  });

  test('the main person alone', () {
    final parts = ViewWallets.split(wallets, People.mainId);
    expect(parts.spending, 100);
    expect(parts.goals, 50);
    expect(parts.toInvest, 200);
    expect(parts.spendingIds, {1});
    expect(parts.defaultIds, {1});
  });

  test('the other person alone: her default wallet is her spending', () {
    final parts = ViewWallets.split(wallets, ana.id);
    expect(parts.spending, 800);
    expect(parts.goals, 0);
    expect(parts.toInvest, 5000);
    expect(parts.spendingIds, {4});
  });

  test('together: each one\'s, summed', () {
    final parts = ViewWallets.split(wallets, null);
    expect(parts.spending, 900);
    expect(parts.goals, 50);
    expect(parts.toInvest, 5200);
    expect(parts.spendingIds, {1, 4});
    expect(parts.defaultIds, {1, 4});
  });
}
