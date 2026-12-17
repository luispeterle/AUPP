import 'package:aupp/models/category-type.dart';
import 'package:aupp/models/category.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/iof-link.dart';
import 'package:aupp/records/refund-link.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'helpers/test_database.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tz.initializeTimeZones();
    ServiceConfig.localTimezone = 'UTC';
  });

  late int conta;

  setUp(() async {
    await TestDatabaseHelper.setupTestDatabase();
    conta = (await ServiceConfig.database.getDefaultWallet())!.id!;
    await RefundLink.loadAccount();
  });

  final software = Category('Software', categoryType: CategoryType.expense);
  final impostos = Category('Impostos', categoryType: CategoryType.expense);
  final outros = Category('Outros', categoryType: CategoryType.income);

  Record record(
    double value,
    String title,
    Category c,
    int day, {
    int? id,
    int hour = 12,
  }) => Record(
    value,
    title,
    c,
    DateTime.utc(2026, 5, day, hour),
    id: id,
    walletId: conta,
  );

  Future<Record> add(Record r) async {
    final id = await ServiceConfig.database.addRecord(r);
    return (await ServiceConfig.database.getRecordById(id))!;
  }

  Future<Record> reread(Record r) async =>
      (await ServiceConfig.database.getRecordById(r.id!))!;

  test('IOF no nome, como palavra', () {
    expect(IofLink.looksLikeIof(record(-1, 'IOF', impostos, 1)), isTrue);
    expect(
      IofLink.looksLikeIof(
        record(-1, 'Iof de compra internacional', impostos, 1),
      ),
      isTrue,
    );
    expect(IofLink.looksLikeIof(record(-1, 'Biofarma', software, 1)), isFalse);
  });

  test('IOF que não vem de compra fica sem o botão', () {
    for (final t in [
      'IOF de Atraso',
      'IOF Rotativo',
      'IOF de Rotativo',
      'IOF Complementar por Renegociação',
      'IOF Financiamento',
      'IOF Saque',
    ]) {
      expect(
        IofLink.canLink(record(-1, t, impostos, 1, id: 1)),
        isFalse,
        reason: t,
      );
    }
    for (final t in [
      'IOF de Compra Internacional',
      'IOF Gerado por Compra em Moeda Estrangeira',
    ]) {
      expect(
        IofLink.canLink(record(-1, t, impostos, 1, id: 1)),
        isTrue,
        reason: t,
      );
    }
  });

  test('"IOF de Volta" do Nubank é sugerido como estorno do IOF', () {
    final compra = record(-29.95, 'Cloudflare', software, 16, id: 1);
    final iof = record(
      -1.05,
      'IOF de Compra Internacional',
      impostos,
      16,
      id: 2,
    );
    final volta = record(1.05, 'IOF de Volta de Cloudflare', outros, 16, id: 3);
    RefundLink.markSuggestions([compra, iof, volta]);
    expect(volta.refundSuggestion, same(iof));
    expect(IofLink.canLink(volta), isFalse);
  });

  test('compras de 2 dias antes a 2 depois, o mesmo dia primeiro', () {
    final iof = record(-0.35, 'IOF', impostos, 10, id: 1);
    final antes2 = record(-10, 'Antes 2', software, 8, id: 2);
    final antes3 = record(-10, 'Antes 3', software, 7, id: 3);
    final depois1 = record(-10, 'Depois 1', software, 11, id: 4);
    final depois3 = record(-10, 'Depois 3', software, 13, id: 5);
    final mesmoDia = record(-10, 'Mesmo dia', software, 10, id: 6, hour: 23);
    final mesmoDia2 = record(-20, 'Mesmo dia 2', software, 10, id: 7, hour: 1);
    final outroIof = record(-0.2, 'IOF Netflix', impostos, 10, id: 8);
    final entrada = record(50, 'Pix recebido', outros, 10, id: 9);
    final lista = IofLink.rank(iof, [
      antes2,
      antes3,
      depois1,
      depois3,
      mesmoDia,
      mesmoDia2,
      outroIof,
      entrada,
      iof,
    ]);
    expect(lista.take(2).map((r) => r.title).toSet(), {
      'Mesmo dia',
      'Mesmo dia 2',
    });
    expect(lista.skip(2).map((r) => r.title), ['Depois 1', 'Antes 2']);
  });

  test('vincular renomeia o IOF e a compra mostra o total', () async {
    final compra = await add(record(-100, 'Cloudflare', software, 10));
    final iof = await add(record(-3.5, 'IOF', impostos, 11));
    expect(IofLink.canLink(iof), isTrue);

    await IofLink.link(iof, compra);

    final linked = await reread(iof);
    expect(linked.title, 'IOF Cloudflare');
    expect(IofLink.canLink(linked), isFalse);
    final c = await reread(compra);
    final todos = <Record?>[c, linked];
    IofLink.markParts(todos);
    expect(c.iofParts, [linked]);
    expect(IofLink.totalOf(c), -103.5);
    // O IOF sai da lista, a compra fica.
    expect(IofLink.withoutJoined(todos), [c]);
    // Sem a compra na lista, o IOF aparece sozinho.
    IofLink.markParts([linked]);
    expect(IofLink.withoutJoined([linked]), [linked]);
    expect(await IofLink.chargesOf(c), hasLength(1));
    expect((await IofLink.purchaseOf(linked))?.id, c.id);
  });

  test('o IOF estornado inteiro sai do total, a compra fica', () async {
    final compra = await add(record(-100, 'Cloudflare', software, 10));
    final iof = await add(record(-3.5, 'IOF', impostos, 10));
    await IofLink.link(iof, compra);
    final estorno = await add(record(3.5, 'Estorno IOF', outros, 12));
    await RefundLink.link(estorno, await reread(iof));

    final c = await reread(compra);
    final i = await reread(iof);
    final e = await reread(estorno);
    // O estorno é do IOF, não da compra: a compra não some nem muda.
    expect(c.refundLink, isNull);
    expect(c.isHidden, isFalse);
    expect(i.isRefundPair && e.isRefundPair, isTrue);
    final todos = <Record?>[c, i, e];
    IofLink.markParts(todos);
    expect(IofLink.totalOf(c), -100);
  });

  test('desvincular devolve o IOF ao extrato', () async {
    final compra = await add(record(-100, 'Cloudflare', software, 10));
    final iof = await add(record(-3.5, 'IOF', impostos, 10));
    await IofLink.link(iof, compra);
    await IofLink.unlink(await reread(iof));

    final i = await reread(iof);
    expect(i.iofLink, isNull);
    final c = await reread(compra);
    IofLink.markParts([c, i]);
    expect(c.iofParts, isEmpty);
    expect(IofLink.totalOf(c), -100);
    expect(IofLink.canLink(i), isTrue);
  });
}
