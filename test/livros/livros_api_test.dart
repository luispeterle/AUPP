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
      'sequencia': 6,
      'hoje_segundos': 2100,
      'terminados_ano': 4,
      'ano': 2026,
    });
    expect(c.livro!.doc, 'a');
    expect(c.linha, '🔥 6 dias · 35 min hoje · 4 em 2026');
    final vazio = CardLivros.fromJson({
      'livro': null,
      'sequencia': 1,
      'hoje_segundos': 0,
      'terminados_ano': 0,
      'ano': 2026,
    });
    expect(vazio.livro, isNull);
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
      'meta': null,
      'paginas_e_livros': [
        {'rotulo': 'Páginas lidas', 'valor': '290'},
      ],
      'paginas_por_semana': [
        {'inicio': '2026-12-21', 'paginas': 8, 'rotulo': 'dez'},
      ],
      'terminados': [],
      'humores': [],
      'ritmo': null,
      'generos': [
        {'nome': 'Ficção', 'total': 2},
      ],
      'tempo': null,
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
    expect(e.tempo, isNull);
    expect(e.horaDoDia, isNull);
    expect(e.calendario.semanas.first[1].nivel, 3);
    expect(e.calendario.semanas.first[0].nivel, -1);
    expect(e.paginasPorSemana.single.paginas, 8);
    expect(e.generos.single.total, 2);
  });
}
