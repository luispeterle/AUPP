// The Livros models read the AUPP API's ready-made screens (made-up books).
import 'package:aupp/livros/livros-api.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> livro({String doc = 'a', String titulo = 'Livro A'}) => {
  'doc': doc,
  'titulo': titulo,
  'autor': 'Autora Um',
  'percentual': 0.42,
  'status': 'lendo',
  'sincronizado_em': 1797800000,
  'sincronizado_texto': 'há 3 h',
  'so_historico': false,
  'tem_capa': true,
};

void main() {
  test('situação diz se tem conta e se o crosspoint respondeu', () {
    expect(situacaoDe({'situacao': 'ok'}), Situacao.ok);
    expect(situacaoDe({'situacao': 'sem_conta'}), Situacao.semConta);
    expect(situacaoDe({'situacao': 'fora_do_ar'}), Situacao.foraDoAr);
    expect(situacaoDe({}), Situacao.foraDoAr);
  });

  test('livro resumido', () {
    final l = LivroResumo.fromJson(livro());
    expect(l.titulo, 'Livro A');
    expect(l.percentual, 0.42);
    expect(l.status, 'lendo');
    expect(l.sincronizadoTexto, 'há 3 h');
    expect(l.temCapa, isTrue);
    final sem = LivroResumo.fromJson({'doc': 'b', 'titulo': 'B'});
    expect(sem.percentual, isNull);
    expect(sem.autor, '');
  });

  test('card do Início', () {
    final c = CardLivros.fromJson({
      'livro': livro(),
      'faltam': 'faltam 240 páginas · ~7 dias',
      'linha': '🔥 6 dias · 22 páginas hoje · 4 em 2026',
    });
    expect(c.livro!.doc, 'a');
    expect(c.faltam, 'faltam 240 páginas · ~7 dias');
    expect(c.linha, '🔥 6 dias · 22 páginas hoje · 4 em 2026');
    final vazio = CardLivros.fromJson({
      'livro': null,
      'linha': '🔥 1 dia',
    });
    expect(vazio.livro, isNull);
    expect(vazio.faltam, isNull);
    expect(vazio.linha, '🔥 1 dia');
    expect(CardLivros.talvez(null), isNull);
  });

  test('biblioteca com abas e o resumo do topo', () {
    final b = Biblioteca.fromJson({
      'situacao': 'ok',
      'saudacao': 'Bom dia',
      'resumo': [
        {'valor': '2', 'rotulo': 'lendo'},
      ],
      'abas': [
        {
          'id': 'lendo',
          'nome': 'Lendo',
          'total': 1,
          'livros': [livro()],
        },
      ],
      'vazia': false,
    });
    expect(b.situacao, Situacao.ok);
    expect(b.saudacao, 'Bom dia');
    expect(b.resumo.single.valor, '2');
    expect(b.abas.single.livros.single.titulo, 'Livro A');
    expect(
      Biblioteca.fromJson({'situacao': 'sem_conta'}).situacao,
      Situacao.semConta,
    );
  });

  test('grifos com o do dia', () {
    final g = Grifos.fromJson({
      'situacao': 'ok',
      'do_dia': {
        'id': '1',
        'doc': 'a',
        'texto': 'Trecho',
        'legenda': 'Cap. 1',
        'livro': livro(),
      },
      'livros': [
        {
          'livro': livro(),
          'grifos': [
            {
              'id': '1',
              'doc': 'a',
              'texto': 'Trecho',
              'nota': 'minha nota',
              'legenda': '',
            },
          ],
        },
      ],
    });
    expect(g.doDia!.texto, 'Trecho');
    expect(g.doDia!.livro!.titulo, 'Livro A');
    expect(g.livros.single.grifos.single.nota, 'minha nota');
  });

  test('estatísticas sem tempo medido', () {
    final e = Estatisticas.fromJson({
      'situacao': 'ok',
      'resumo': [
        {'rotulo': 'Páginas lidas', 'valor': '290'},
      ],
      'terminados': [],
      'humores': [],
      'ritmo': null,
      'generos': [
        {'nome': 'Ficção', 'total': 2},
      ],
      'calendario': {
        'escala': 'mes',
        'voltar': 0,
        'rotulo': 'dezembro de 2026',
        'titulo_mao': 'Meu mês',
        'semanas': [
          [
            {'dia': '2026-11-30', 'nivel': -1},
            {
              'dia': '2026-12-01',
              'nivel': 3,
              'paginas': 30,
              'segundos': null,
              'sem_medida': false,
            },
          ],
        ],
        'resumo': [
          {'rotulo': 'dias de leitura', 'valor': '5'},
        ],
        'humores': [],
      },
      'hora_do_dia': null,
      'dia_da_semana': null,
      'aparelhos': [],
    });
    expect(e.resumo.single.valor, '290');
    expect(e.horaDoDia, isNull);
    expect(e.calendario.semanas.first[1].nivel, 3);
    expect(e.calendario.semanas.first[0].nivel, -1);
    expect(e.generos.single.total, 2);
  });

  test('o dia com livros, em páginas', () {
    final d = DiaDeLeitura.fromJson({
      'situacao': 'ok',
      'dia': '2026-12-22',
      'rotulo': 'Hoje',
      'data': 'ter, 22 dez',
      'hoje': true,
      'anterior': '2026-12-21',
      'seguinte': null,
      'paginas': 11,
      'livros': [
        {
          'doc': 'a',
          'titulo': 'Livro A',
          'tem_capa': true,
          'paginas': 11,
          'trecho': '7% a 11%',
        },
      ],
    });
    expect(d.hoje, isTrue);
    expect(d.seguinte, isNull);
    expect(d.livros.single.trecho, '7% a 11%');
    expect(d.livros.single.temCapa, isTrue, reason: 'a capa do livro aparece no cartão do dia');
    final sem = DiaDeLeitura.fromJson({
      'situacao': 'ok',
      'dia': '2026-12-03',
      'paginas': 0,
      'livros': [],
    });
    expect(sem.paginas, 0);
    expect(sem.livros, isEmpty);
    expect(DiaDeLeitura.fromJson({'situacao': 'sem_conta'}).situacao, Situacao.semConta);
  });

  test('os eventos da linha do tempo dizem se o livro tem capa', () {
    final l = LinhaDoTempo.fromJson({
      'situacao': 'ok',
      'dias': [
        {
          'dia': '2026-12-22',
          'rotulo': 'Hoje',
          'eventos': [
            {'doc': 'a', 'titulo': 'Livro A', 'tem_capa': true, 'texto': 'Leu 8 páginas', 'terminado': false},
            {'doc': 'b', 'titulo': 'Livro B', 'texto': 'Abriu em 10%', 'terminado': false},
          ],
        },
      ],
    });
    expect(l.dias.single.eventos.map((e) => e.temCapa), [true, false]);
  });
}
