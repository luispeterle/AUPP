import 'dart:convert';
import 'dart:typed_data';

import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/spaces.dart';

/// Whether the AUPP API could ask the crosspoint-sync for the screen.
enum Situacao { ok, semConta, foraDoAr }

Situacao situacaoDe(Map<String, dynamic> j) => switch (j['situacao']) {
  'ok' => Situacao.ok,
  'sem_conta' => Situacao.semConta,
  _ => Situacao.foraDoAr,
};

typedef _J = Map<String, dynamic>;

List<T> _lista<T>(Object? v, T Function(_J) f) => [
  for (final e in (v as List? ?? const [])) f(e as _J),
];

double? _num(Object? v) => (v as num?)?.toDouble();
int _int(Object? v) => (v as num?)?.toInt() ?? 0;
String _str(Object? v) => v as String? ?? '';

/// A label and its value, as the panel's tiles show them.
class Bloco {
  const Bloco(this.rotulo, this.valor);
  final String rotulo;
  final String valor;
  factory Bloco.fromJson(_J j) => Bloco(_str(j['rotulo']), _str(j['valor']));
}

class LivroResumo {
  const LivroResumo({
    required this.doc,
    required this.titulo,
    this.autor = '',
    this.percentual,
    this.status,
    this.sincronizadoTexto,
    this.soHistorico = false,
    this.temCapa = false,
  });

  final String doc;
  final String titulo;
  final String autor;

  /// 0 to 1; null when unknown.
  final double? percentual;

  /// `lendo`, `pausado`, `terminado`, `abandonado` or null.
  final String? status;

  /// "há 3 h".
  final String? sincronizadoTexto;
  final bool soHistorico;
  final bool temCapa;

  factory LivroResumo.fromJson(_J j) => LivroResumo(
    doc: _str(j['doc']),
    titulo: _str(j['titulo']),
    autor: _str(j['autor']),
    percentual: _num(j['percentual']),
    status: j['status'] as String?,
    sincronizadoTexto: j['sincronizado_texto'] as String?,
    soHistorico: j['so_historico'] == true,
    temCapa: j['tem_capa'] == true,
  );
}

/// The Livros card on the Início (`livros` of `familia.inicio`).
class CardLivros {
  const CardLivros({
    this.livro,
    required this.sequencia,
    required this.hojeSegundos,
    required this.terminadosAno,
    required this.ano,
  });

  final LivroResumo? livro;
  final int sequencia;
  final int hojeSegundos;
  final int terminadosAno;
  final int ano;

  factory CardLivros.fromJson(_J j) => CardLivros(
    livro: j['livro'] == null ? null : LivroResumo.fromJson(j['livro'] as _J),
    sequencia: _int(j['sequencia']),
    hojeSegundos: _int(j['hoje_segundos']),
    terminadosAno: _int(j['terminados_ano']),
    ano: _int(j['ano']),
  );

  /// None when the API sent none (no sync account, or the crosspoint is off).
  static CardLivros? talvez(Object? j) => j is _J ? CardLivros.fromJson(j) : null;

  /// "🔥 6 dias · 35 min hoje · 4 em 2026": the parts at zero drop out.
  String get linha {
    final minutos = (hojeSegundos / 60).round();
    return [
      '🔥 $sequencia ${sequencia == 1 ? 'dia' : 'dias'}',
      if (minutos > 0) '$minutos min hoje',
      if (terminadosAno > 0) '$terminadosAno em $ano',
    ].join(' · ');
  }
}

class Aba {
  const Aba({required this.id, required this.nome, required this.total, required this.livros});
  final String id;
  final String nome;
  final int total;
  final List<LivroResumo> livros;
  factory Aba.fromJson(_J j) => Aba(
    id: _str(j['id']),
    nome: _str(j['nome']),
    total: _int(j['total']),
    livros: _lista(j['livros'], LivroResumo.fromJson),
  );
}

class Biblioteca {
  const Biblioteca({
    required this.situacao,
    this.saudacao = '',
    this.resumo = const [],
    this.abas = const [],
    this.vazia = true,
  });

  final Situacao situacao;
  final String saudacao;

  /// The three numbers on top: `valor` big, `rotulo` small.
  final List<Bloco> resumo;
  final List<Aba> abas;
  final bool vazia;

  factory Biblioteca.fromJson(_J j) => Biblioteca(
    situacao: situacaoDe(j),
    saudacao: _str(j['saudacao']),
    resumo: [
      for (final r in (j['resumo'] as List? ?? const []))
        Bloco(_str((r as _J)['rotulo']), _str(r['valor'])),
    ],
    abas: _lista(j['abas'], Aba.fromJson),
    vazia: j['vazia'] != false,
  );
}

class Grifo {
  const Grifo({
    required this.id,
    required this.doc,
    required this.texto,
    this.nota,
    this.legenda = '',
    this.capitulo,
    this.livro,
  });

  final String id;
  final String doc;
  final String texto;
  final String? nota;
  final String? capitulo;

  /// "Cap. 1 · 21 dez".
  final String legenda;

  /// Only on the clipping of the day.
  final LivroResumo? livro;

  factory Grifo.fromJson(_J j) => Grifo(
    id: _str(j['id']),
    doc: _str(j['doc']),
    texto: _str(j['texto']),
    nota: j['nota'] as String?,
    legenda: _str(j['legenda']),
    capitulo: (j['capitulo'] as String?)?.trim().isEmpty ?? true ? null : j['capitulo'] as String,
    livro: j['livro'] == null ? null : LivroResumo.fromJson(j['livro'] as _J),
  );
}

class GrifosDoLivro {
  const GrifosDoLivro(this.livro, this.grifos);
  final LivroResumo livro;
  final List<Grifo> grifos;
}

class Grifos {
  const Grifos({required this.situacao, this.doDia, this.livros = const []});
  final Situacao situacao;
  final Grifo? doDia;
  final List<GrifosDoLivro> livros;

  factory Grifos.fromJson(_J j) => Grifos(
    situacao: situacaoDe(j),
    doDia: j['do_dia'] == null ? null : Grifo.fromJson(j['do_dia'] as _J),
    livros: _lista(
      j['livros'],
      (g) => GrifosDoLivro(LivroResumo.fromJson(g['livro'] as _J), _lista(g['grifos'], Grifo.fromJson)),
    ),
  );
}

/// A mood or genre with how many books carry it.
class Etiqueta {
  const Etiqueta(this.nome, this.total, [this.emoji = '']);
  final String nome;
  final int total;
  final String emoji;
  factory Etiqueta.fromJson(_J j) => Etiqueta(_str(j['nome']), _int(j['total']), _str(j['emoji']));
}

class Celula {
  const Celula({required this.dia, required this.nivel, this.paginas = 0, this.segundos, this.semMedida = false});

  final String dia;

  /// 0 not read, 1-4 the shade, -1 outside the period (or still to come).
  final int nivel;
  final double paginas;
  final double? segundos;
  final bool semMedida;

  factory Celula.fromJson(_J j) => Celula(
    dia: _str(j['dia']),
    nivel: (j['nivel'] as num?)?.toInt() ?? -1,
    paginas: _num(j['paginas']) ?? 0,
    segundos: _num(j['segundos']),
    semMedida: j['sem_medida'] == true,
  );
}

class Calendario {
  const Calendario({
    required this.escala,
    required this.voltar,
    required this.rotulo,
    required this.tituloMao,
    required this.semanas,
    required this.resumo,
    required this.humores,
  });

  final String escala;
  final int voltar;
  final String rotulo;
  final String tituloMao;

  /// Each week Monday to Sunday, oldest first.
  final List<List<Celula>> semanas;
  final List<Bloco> resumo;
  final List<String> humores;

  factory Calendario.fromJson(_J j) => Calendario(
    escala: _str(j['escala']),
    voltar: _int(j['voltar']),
    rotulo: _str(j['rotulo']),
    tituloMao: _str(j['titulo_mao']),
    semanas: [
      for (final s in (j['semanas'] as List? ?? const [])) _lista(s, Celula.fromJson),
    ],
    resumo: _lista(j['resumo'], Bloco.fromJson),
    humores: [for (final h in (j['humores'] as List? ?? const [])) h as String],
  );
}

class Barra {
  const Barra(this.rotulo, this.segundos, this.texto);
  final String rotulo;
  final double segundos;
  final String texto;
}

class Terminado {
  const Terminado(this.doc, this.titulo, this.data);
  final String doc;
  final String titulo;
  final String data;
}

class Estatisticas {
  const Estatisticas({
    required this.situacao,
    this.resumo = const [],
    this.terminados = const [],
    this.humores = const [],
    this.ritmo,
    this.generos = const [],
    required this.calendario,
    this.horaDoDia,
    this.diaDaSemana,
    this.aparelhos = const [],
  });

  final Situacao situacao;

  /// The general summary: totals since the start, each tile naming its period when it is another.
  final List<Bloco> resumo;
  final List<Terminado> terminados;
  final List<Etiqueta> humores;
  final Etiqueta? ritmo;
  final List<Etiqueta> generos;
  final Calendario calendario;

  /// Null without reading time measured by a reader.
  final List<Barra>? horaDoDia;
  final List<Barra>? diaDaSemana;
  final List<String> aparelhos;

  static List<Barra>? _barras(Object? v) => v is List
      ? [for (final b in v) Barra(_str((b as _J)['rotulo']), _num(b['segundos']) ?? 0, _str(b['texto']))]
      : null;

  factory Estatisticas.fromJson(_J j) => Estatisticas(
    situacao: situacaoDe(j),
    resumo: _lista(j['resumo'], Bloco.fromJson),
    terminados: _lista(j['terminados'], (t) => Terminado(_str(t['doc']), _str(t['titulo']), _str(t['data']))),
    humores: _lista(j['humores'], Etiqueta.fromJson),
    ritmo: j['ritmo'] is _J ? Etiqueta.fromJson(j['ritmo'] as _J) : null,
    generos: _lista(j['generos'], Etiqueta.fromJson),
    calendario: Calendario.fromJson(j['calendario'] as _J? ?? const {}),
    horaDoDia: _barras(j['hora_do_dia']),
    diaDaSemana: _barras(j['dia_da_semana']),
    aparelhos: [for (final a in (j['aparelhos'] as List? ?? const [])) a as String],
  );
}

/// A book read on a day: its time, pages, stretch and the sessions a reader measured.
class LivroDoDia {
  const LivroDoDia({required this.doc, required this.titulo, this.tempo, this.paginas = 0, this.trecho, this.sessoes = const []});
  final String doc;
  final String titulo;

  /// Null without reading time measured by a reader.
  final String? tempo;
  final int paginas;

  /// "7% a 11%", or null when the book did not move.
  final String? trecho;

  /// "17:04 · 1 h 11 min".
  final List<String> sessoes;

  factory LivroDoDia.fromJson(_J j) => LivroDoDia(
    doc: _str(j['doc']),
    titulo: _str(j['titulo']),
    tempo: j['tempo'] as String?,
    paginas: _int(j['paginas']),
    trecho: j['trecho'] as String?,
    sessoes: [for (final s in (j['sessoes'] as List? ?? const [])) s as String],
  );
}

/// One day's summary, the card at the top of Stats (`livros.dia`).
class DiaDeLeitura {
  const DiaDeLeitura({
    required this.situacao,
    this.dia = '',
    this.rotulo = '',
    this.data = '',
    this.hoje = false,
    this.anterior,
    this.seguinte,
    this.tempo,
    this.paginas = 0,
    this.livros = const [],
  });

  final Situacao situacao;

  /// "2026-12-22".
  final String dia;

  /// "Hoje", "Ontem" or "seg, 21 dez".
  final String rotulo;

  /// "ter, 22 dez".
  final String data;
  final bool hoje;

  /// The day before and after, null where there is nowhere to go.
  final String? anterior;
  final String? seguinte;

  /// Null without reading time measured by a reader.
  final String? tempo;
  final int paginas;
  final List<LivroDoDia> livros;

  factory DiaDeLeitura.fromJson(_J j) => DiaDeLeitura(
    situacao: situacaoDe(j),
    dia: _str(j['dia']),
    rotulo: _str(j['rotulo']),
    data: _str(j['data']),
    hoje: j['hoje'] == true,
    anterior: j['anterior'] as String?,
    seguinte: j['seguinte'] as String?,
    tempo: j['tempo'] as String?,
    paginas: _int(j['paginas']),
    livros: _lista(j['livros'], LivroDoDia.fromJson),
  );
}

class Evento {
  const Evento(this.doc, this.titulo, this.texto, this.detalhe, this.terminado);
  final String doc;
  final String titulo;
  final String texto;
  final String? detalhe;
  final bool terminado;
}

class DiaDaLinha {
  const DiaDaLinha(this.dia, this.rotulo, this.eventos);
  final String dia;
  final String rotulo;
  final List<Evento> eventos;
}

class LinhaDoTempo {
  const LinhaDoTempo({required this.situacao, this.lendo = const [], this.dias = const [], this.mais = false});
  final Situacao situacao;
  final List<LivroResumo> lendo;
  final List<DiaDaLinha> dias;
  final bool mais;

  factory LinhaDoTempo.fromJson(_J j) => LinhaDoTempo(
    situacao: situacaoDe(j),
    lendo: _lista(j['lendo'], LivroResumo.fromJson),
    dias: _lista(
      j['dias'],
      (d) => DiaDaLinha(
        _str(d['dia']),
        _str(d['rotulo']),
        _lista(d['eventos'], (e) => Evento(_str(e['doc']), _str(e['titulo']), _str(e['texto']), e['detalhe'] as String?, e['terminado'] == true)),
      ),
    ),
    mais: j['mais'] == true,
  );
}

class DiaDoLivro {
  const DiaDoLivro(this.dia, this.rotulo, this.paginas, this.de, this.ate);
  final String dia;
  final String rotulo;
  final double paginas;
  final double de;
  final double ate;
}

class Proximo {
  const Proximo(this.serie, this.titulo, this.posicao, this.ano);
  final String? serie;
  final String titulo;
  final String? posicao;
  final int? ano;
}

class LivroDetalhe {
  const LivroDetalhe({
    required this.situacao,
    this.livro,
    this.generos = const [],
    this.humores = const [],
    this.ritmo,
    this.avisos = const [],
    this.serie,
    this.serieTexto,
    this.ano,
    this.aparelho,
    this.nota,
    this.notaPessoal,
    this.estatisticas = const [],
    this.atividade = const [],
    this.grifos = const [],
    this.sobre,
    this.proximo,
  });

  final Situacao situacao;

  /// Null when the book isn't in the library anymore.
  final LivroResumo? livro;
  final List<String> generos;
  final List<Etiqueta> humores;
  final Etiqueta? ritmo;
  final List<String> avisos;
  final String? serie;

  /// "Série A, livro 1".
  final String? serieTexto;
  final int? ano;

  /// The reader that synced last.
  final String? aparelho;

  /// Hardcover's rating, "4.1".
  final String? nota;
  final double? notaPessoal;
  final List<Bloco> estatisticas;
  final List<DiaDoLivro> atividade;
  final List<Grifo> grifos;
  final String? sobre;
  final Proximo? proximo;

  factory LivroDetalhe.fromJson(_J j) {
    final l = j['livro'] as _J?;
    final p = j['proximo'] as _J?;
    return LivroDetalhe(
      situacao: situacaoDe(j),
      livro: l == null ? null : LivroResumo.fromJson(l),
      generos: [for (final g in (l?['generos'] as List? ?? const [])) g as String],
      humores: _lista(l?['humores'], Etiqueta.fromJson),
      ritmo: l?['ritmo'] is _J ? Etiqueta.fromJson(l!['ritmo'] as _J) : null,
      avisos: [for (final a in (l?['avisos'] as List? ?? const [])) a as String],
      serie: l?['serie'] as String?,
      serieTexto: l?['serie_texto'] as String?,
      ano: (l?['ano'] as num?)?.toInt(),
      aparelho: l?['aparelho'] as String?,
      nota: l?['nota'] as String?,
      notaPessoal: _num(l?['nota_pessoal']),
      estatisticas: _lista(j['estatisticas'], Bloco.fromJson),
      atividade: _lista(
        j['atividade'],
        (d) => DiaDoLivro(_str(d['dia']), _str(d['rotulo']), _num(d['paginas']) ?? 0, _num(d['de']) ?? 0, _num(d['ate']) ?? 0),
      ),
      grifos: _lista(j['grifos'], Grifo.fromJson),
      sobre: j['sobre'] as String?,
      proximo: p == null
          ? null
          : Proximo(p['serie'] as String?, _str(p['titulo']), p['posicao'] as String?, (p['ano'] as num?)?.toInt()),
    );
  }
}

/// The stats card to share (`StatsShare`): a week, a month or a year.
class CardCompartilhar {
  const CardCompartilhar({
    required this.situacao,
    this.titulo = '',
    this.nome = '',
    this.numeros = const [],
    this.capas = const [],
    this.humores = const [],
    this.graficoRotulo = '',
    this.barras = const [],
    this.texto = '',
    this.podeVoltar = false,
  });

  final Situacao situacao;

  /// "2026 em livros".
  final String titulo;

  /// "2026", "Dezembro", "Esta semana".
  final String nome;
  final List<Bloco> numeros;

  /// Docs of the finished books, then the ones read, newest first.
  final List<String> capas;
  final List<String> humores;
  final String graficoRotulo;
  final List<({int paginas, bool atual})> barras;

  /// The text that goes with the image.
  final String texto;
  final bool podeVoltar;

  factory CardCompartilhar.fromJson(_J j) => CardCompartilhar(
    situacao: situacaoDe(j),
    titulo: _str(j['titulo']),
    nome: _str(j['nome']),
    numeros: _lista(j['numeros'], Bloco.fromJson),
    capas: [for (final c in (j['capas'] as List? ?? const [])) c as String],
    humores: [for (final h in (j['humores'] as List? ?? const [])) h as String],
    graficoRotulo: _str((j['grafico'] as _J?)?['rotulo']),
    barras: _lista((j['grafico'] as _J?)?['barras'], (b) => (paginas: _int(b['paginas']), atual: b['atual'] == true)),
    texto: _str(j['texto']),
    podeVoltar: j['pode_voltar'] == true,
  );
}

/// What the Livros screens change, by the routes the panel uses; the tests
/// give a fake. Each one answers whether the crosspoint took it.
class EdicoesLivros {
  const EdicoesLivros();

  Future<bool> status(String doc, String? status) => LivrosApi.editar('livros.status', {'doc': doc, 'status': status});

  Future<bool> info(String doc, {required String titulo, required String autor}) =>
      LivrosApi.editar('livros.info', {'doc': doc, 'titulo': titulo, 'autor': autor});

  /// [doc] becomes part of [em]: its progress, clippings and stats move there.
  Future<bool> juntar(String doc, String em) => LivrosApi.editar('livros.juntar', {'doc': doc, 'em': em});

  Future<bool> apagarGrifo(String doc, String id) => LivrosApi.editar('livros.apagar_grifo', {'doc': doc, 'id': id});

  Future<bool> notaGrifo(String doc, String id, String? nota) =>
      LivrosApi.editar('livros.nota_grifo', {'doc': doc, 'id': id, 'nota': nota});

  Future<Uint8List?> capa(String doc) => LivrosApi.capa(doc);

  /// The other books, to merge one into the open book.
  Future<List<LivroResumo>> outrosLivros(String doc) async {
    final b = await LivrosApi.biblioteca();
    final vistos = <String>{doc};
    return [
      for (final a in b.abas)
        for (final l in a.livros)
          if (vistos.add(l.doc)) l,
    ];
  }
}

/// The Livros screens, each one request to the AUPP API (`livros.*`), which
/// asks the crosspoint-sync with the account of who is logged in.
class LivrosApi {
  LivrosApi._();

  static Future<_J> _call(String method, [Map<String, Object?> args = const {}]) async {
    final r = await ApiClient.instance!.call(Spaces.home, method, args);
    return r is _J ? r : const {'situacao': 'fora_do_ar'};
  }

  static Future<Biblioteca> biblioteca() async => Biblioteca.fromJson(await _call('livros.biblioteca'));

  static Future<LivroDetalhe> livro(String doc) async =>
      LivroDetalhe.fromJson(await _call('livros.livro', {'doc': doc}));

  static Future<Estatisticas> estatisticas({String escala = 'ano', int voltar = 0}) async =>
      Estatisticas.fromJson(await _call('livros.estatisticas', {'escala': escala, 'voltar': voltar}));

  /// The summary of [dia] ("AAAA-MM-DD"), today when null.
  static Future<DiaDeLeitura> dia([String? dia]) async =>
      DiaDeLeitura.fromJson(await _call('livros.dia', {'dia': ?dia}));

  static Future<LinhaDoTempo> linhaDoTempo({int pagina = 0}) async =>
      LinhaDoTempo.fromJson(await _call('livros.linha_do_tempo', {'pagina': pagina}));

  static Future<Grifos> grifos() async => Grifos.fromJson(await _call('livros.grifos'));

  static Future<_J> widget() => _call('livros.widget');

  static Future<CardCompartilhar> compartilhar({String periodo = 'ano', int voltar = 0}) async =>
      CardCompartilhar.fromJson(await _call('livros.compartilhar', {'periodo': periodo, 'voltar': voltar}));

  /// An edit; true when the crosspoint took it.
  static Future<bool> editar(String method, Map<String, Object?> args) async {
    try {
      return situacaoDe(await _call(method, args)) == Situacao.ok;
    } catch (_) {
      return false;
    }
  }

  static final Map<String, Future<Uint8List?>> _capas = {};

  /// The cover of [doc] (null without one), asked once per run.
  static Future<Uint8List?> capa(String doc) => _capas.putIfAbsent(doc, () async {
    try {
      final r = await _call('livros.capa', {'doc': doc});
      final b = r['base64'] as String?;
      return b == null ? null : base64Decode(b);
    } catch (_) {
      _capas.remove(doc);
      return null;
    }
  });
}
