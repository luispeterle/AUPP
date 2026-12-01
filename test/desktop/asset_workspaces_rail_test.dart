import 'package:aupp/desktop/asset-workspaces.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  AssetWorkspaces withStandby(List<String> tickers, List<String> held) {
    final workspaces = AssetWorkspaces()..held = held;
    for (final ticker in tickers) {
      workspaces.workspaces.add(AssetWorkspace(ticker)..standby = true);
    }
    return workspaces;
  }

  List<String> tickers(List<AssetWorkspace> list) => [
    for (final w in list) w.ticker,
  ];

  test('moved takes an item down and up', () {
    expect(AssetWorkspaces.moved(['A', 'B', 'C'], 0, 2), ['B', 'C', 'A']);
    expect(AssetWorkspaces.moved(['A', 'B', 'C'], 2, 0), ['C', 'A', 'B']);
    expect(AssetWorkspaces.moved(['A', 'B', 'C'], 1, 1), ['A', 'B', 'C']);
  });

  test('what is held is not among the others, whatever the case', () {
    final w = withStandby(['PETR4', 'wege3', 'VALE3'], ['WEGE3']);
    expect(w.isHeld('wege3'), isTrue);
    expect(tickers(w.temporary), ['PETR4', 'VALE3']);
  });

  test('one bought leaves the others', () {
    final w = withStandby(['PETR4', 'VALE3'], ['WEGE3']);
    w.held = ['WEGE3', 'VALE3'];
    expect(tickers(w.temporary), ['PETR4']);
  });

  test('the others reorder among themselves only', () {
    final w = withStandby(['PETR4', 'WEGE3', 'VALE3', 'ITUB4'], ['WEGE3']);
    w.reorderTemporary(2, 0);
    expect(tickers(w.temporary), ['ITUB4', 'PETR4', 'VALE3']);
    expect(w.held, ['WEGE3']);
  });

  test('the held reorder among themselves only', () {
    final w = withStandby(['PETR4'], ['WEGE3', 'BBAS3', 'BTC']);
    w.reorderHeld(2, 0);
    expect(w.held, ['BTC', 'WEGE3', 'BBAS3']);
    expect(tickers(w.temporary), ['PETR4']);
  });
}
