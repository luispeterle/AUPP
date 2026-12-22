import 'package:flutter/material.dart';

import 'calendario-leitura.dart';
import 'compartilhar-livros.dart';
import 'edicoes-livros.dart';
import 'graficos-livros.dart';
import 'livro-page.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// The panel's Stats (`Stats.jsx`): "Visão geral" and "Linha do tempo".
class EstatisticasView extends StatefulWidget {
  const EstatisticasView({super.key, this.carregar, this.carregarLinha, this.carregarCompartilhar, this.edicoes = const EdicoesLivros()});

  final Future<Estatisticas> Function(String escala, int voltar)? carregar;
  final Future<LinhaDoTempo> Function(int pagina)? carregarLinha;
  final Future<CardCompartilhar> Function(String periodo, int voltar)? carregarCompartilhar;
  final EdicoesLivros edicoes;

  @override
  State<EstatisticasView> createState() => _EstatisticasViewState();
}

class _EstatisticasViewState extends State<EstatisticasView> {
  bool _linha = false;

  @override
  Widget build(BuildContext context) {
    final largo = MediaQuery.sizeOf(context).width >= 768;
    final cabecalho = [
      Row(
        children: [
          Expanded(child: Text('Como você lê', style: estiloTitulo(context, largo ? 36 : 30))),
          IconButton(
            tooltip: 'Compartilhar estatísticas',
            icon: Icon(Icons.ios_share, color: CoresLivros.of(context).s(600)),
            onPressed: () => abrirCompartilhar(context, FolhaEstatisticas(carregar: widget.carregarCompartilhar, capa: widget.edicoes.capa)),
          ),
        ],
      ),
      const SizedBox(height: 12),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _Aba(nome: 'Visão geral', ativa: !_linha, onTap: () => setState(() => _linha = false)),
            _Aba(nome: 'Linha do tempo', ativa: _linha, onTap: () => setState(() => _linha = true)),
          ],
        ),
      ),
    ];
    final padding = EdgeInsets.fromLTRB(largo ? 32 : 16, 24, largo ? 32 : 16, 24);
    return IndexedStack(
      index: _linha ? 1 : 0,
      children: [
        _VisaoGeral(
          carregar: widget.carregar ?? (e, v) => LivrosApi.estatisticas(escala: e, voltar: v),
          cabecalho: cabecalho,
          padding: padding,
          edicoes: widget.edicoes,
        ),
        _linha
            ? _Linha(carregar: widget.carregarLinha ?? (p) => LivrosApi.linhaDoTempo(pagina: p), cabecalho: cabecalho, padding: padding)
            : const SizedBox(),
      ],
    );
  }
}

class _Aba extends StatelessWidget {
  const _Aba({required this.nome, required this.ativa, required this.onTap});
  final String nome;
  final bool ativa;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(right: 20),
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(vertical: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(border: Border(bottom: BorderSide(width: 2, color: ativa ? c.b(500) : Colors.transparent))),
        child: Text(nome, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: ativa ? c.b(700) : c.s(500))),
      ),
    );
  }
}

/// Overview. A new calendar scale or period asks again, but the page stays
/// in place with the old numbers until the new ones arrive.
class _VisaoGeral extends StatefulWidget {
  const _VisaoGeral({required this.carregar, required this.cabecalho, required this.padding, required this.edicoes});
  final Future<Estatisticas> Function(String escala, int voltar) carregar;
  final List<Widget> cabecalho;
  final EdgeInsets padding;
  final EdicoesLivros edicoes;

  @override
  State<_VisaoGeral> createState() => _VisaoGeralState();
}

class _VisaoGeralState extends State<_VisaoGeral> {
  Estatisticas? _e;
  bool _buscando = true;
  String _escala = 'ano';
  int _voltar = 0;

  @override
  void initState() {
    super.initState();
    _buscar();
  }

  Future<void> _buscar() async {
    final escala = _escala, voltar = _voltar;
    setState(() => _buscando = true);
    Estatisticas? novo;
    try {
      novo = await widget.carregar(escala, voltar);
    } catch (_) {
      novo = null;
    }
    if (!mounted || escala != _escala || voltar != _voltar) return;
    setState(() {
      _buscando = false;
      // A failed refresh keeps what is on screen.
      if (novo != null && (novo.situacao == Situacao.ok || _e == null)) _e = novo;
      if (novo == null && _e?.situacao != Situacao.ok) _e = null;
    });
  }

  Future<void> _meta(Meta? atual) async {
    final ano = atual?.ano ?? DateTime.now().year;
    final r = await pedirMeta(context, ano, atual?.alvo);
    if (r == null || !mounted) return;
    await aplicarEdicao(context, widget.edicoes.meta(ano, r.alvo), recarregar: _buscar);
  }

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final e = _e;
    if (e == null && _buscando) {
      return Center(child: CircularProgressIndicator(color: c.b(500)));
    }
    if (e == null || e.situacao != Situacao.ok) {
      return ListView(
        padding: widget.padding,
        children: [...widget.cabecalho, SemDados(situacao: e?.situacao ?? Situacao.foraDoAr, onTentar: _buscar)],
      );
    }
    final largo = MediaQuery.sizeOf(context).width >= 768;
    Widget doisLados(List<Widget> filhos) => largo && filhos.length == 2
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Expanded(child: filhos[0]), const SizedBox(width: 16), Expanded(child: filhos[1])],
          )
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: filhos);
    return RefreshIndicator(
      onRefresh: _buscar,
      color: c.b(500),
      child: ListView(
        padding: widget.padding,
        children: [
          ...widget.cabecalho,
          if (e.meta case final m?)
            _Meta(m, onTap: () => _meta(m))
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: c.b(600)),
                onPressed: () => _meta(null),
                icon: const Icon(Icons.flag_outlined, size: 18),
                label: Text('Definir meta de ${DateTime.now().year}'),
              ),
            ),
          const TituloSecao('Páginas e livros'),
          if (e.paginasELivros.isNotEmpty) Blocos(e.paginasELivros, colunas: largo ? 3 : 2),
          if (e.paginasPorSemana.isNotEmpty) PaginasPorSemana(e.paginasPorSemana),
          if (e.terminados.isNotEmpty) Terminados(e.terminados),
          if (e.humores.isNotEmpty || e.generos.isNotEmpty) ...[
            const TituloSecao('O que você lê', topo: 40),
            doisLados([
              if (e.humores.isNotEmpty)
                Cartao(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Seus humores', style: estiloTitulo(context, 18)),
                      AdesivosHumor(e.humores),
                      if (e.ritmo case final r?) ...[
                        const SizedBox(height: 12),
                        Text('Quase sempre ${r.nome.toLowerCase()} ${r.emoji}', style: estiloPequeno(context)),
                      ],
                    ],
                  ),
                ),
              if (e.generos.isNotEmpty)
                Cartao(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Seus gêneros', style: estiloTitulo(context, 18)),
                      const SizedBox(height: 12),
                      Estante(e.generos),
                    ],
                  ),
                ),
            ]),
          ],
          if (e.tempo case final t?) ...[
            const TituloSecao('Tempo de leitura', topo: 40),
            Blocos(t, colunas: largo ? 4 : 2),
          ],
          AnimatedOpacity(
            opacity: _buscando ? 0.5 : 1,
            duration: const Duration(milliseconds: 150),
            child: CalendarioLeitura(
              calendario: e.calendario,
              onEscala: (escala) {
                if (escala == _escala) return;
                _escala = escala;
                _voltar = 0;
                _buscar();
              },
              onVoltar: (v) {
                _voltar = v.clamp(0, 100);
                _buscar();
              },
            ),
          ),
          if (e.horaDoDia != null || e.diaDaSemana != null)
            doisLados([
              if (e.horaDoDia case final h?) Barras(titulo: 'Hora do dia', barras: h),
              if (e.diaDaSemana case final d?) Barras(titulo: 'Dia da semana', barras: d),
            ]),
          if (e.aparelhos.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text(e.aparelhos.join(' · '), textAlign: TextAlign.center, style: estiloMono(context, 10.5, cor: c.s(400))),
          ],
        ],
      ),
    );
  }
}

/// `ReadingGoalCard`.
class _Meta extends StatelessWidget {
  const _Meta(this.meta, {required this.onTap});
  final Meta meta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Cartao(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Sobrancelha('Meta de ${meta.ano}'),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text('${meta.feitos} de ${meta.alvo} livros', style: estiloTitulo(context, 20, forte: true))),
              Text(pct(meta.alvo == 0 ? 0 : meta.feitos / meta.alvo), style: estiloMono(context, 12, cor: c.b(600))),
            ],
          ),
          const SizedBox(height: 10),
          BarraProgresso(valor: meta.alvo == 0 ? 0 : (meta.feitos / meta.alvo).clamp(0, 1), altura: 8),
        ],
      ),
    );
  }
}

/// Timeline: the books being read, then day by day what moved, 21 days a
/// page.
class _Linha extends StatefulWidget {
  const _Linha({required this.carregar, required this.cabecalho, required this.padding});
  final Future<LinhaDoTempo> Function(int pagina) carregar;
  final List<Widget> cabecalho;
  final EdgeInsets padding;

  @override
  State<_Linha> createState() => _LinhaState();
}

class _LinhaState extends State<_Linha> {
  final _dias = <DiaDaLinha>[];
  List<LivroResumo> _lendo = const [];
  bool _mais = false;
  int _pagina = 0;
  bool _buscando = false;
  Situacao? _situacao;

  @override
  void initState() {
    super.initState();
    _buscar(0);
  }

  Future<void> _buscar(int pagina) async {
    setState(() => _buscando = true);
    LinhaDoTempo? l;
    try {
      l = await widget.carregar(pagina);
    } catch (_) {
      l = null;
    }
    if (!mounted) return;
    setState(() {
      _buscando = false;
      if (l == null || l.situacao != Situacao.ok) {
        if (pagina == 0) _situacao = l?.situacao ?? Situacao.foraDoAr;
        return;
      }
      _situacao = Situacao.ok;
      if (pagina == 0) {
        _dias.clear();
        _lendo = l.lendo;
      }
      _dias.addAll(l.dias);
      _mais = l.mais;
      _pagina = pagina;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    if (_situacao == null) return Center(child: CircularProgressIndicator(color: c.b(500)));
    return RefreshIndicator(
      onRefresh: () => _buscar(0),
      color: c.b(500),
      child: ListView(
        padding: widget.padding,
        children: [
          ...widget.cabecalho,
          if (_situacao != Situacao.ok)
            SemDados(situacao: _situacao!, onTentar: () => _buscar(0))
          else ...[
            if (_lendo.isNotEmpty) _Lendo(_lendo),
            if (_dias.isEmpty)
              const Vazio(icone: Icons.calendar_month_outlined, nota: 'Todo dia conta', titulo: 'Sua linha do tempo começa logo')
            else ...[
              const SizedBox(height: 24),
              for (final (i, d) in _dias.indexed) _Dia(d, ultimo: i == _dias.length - 1 && !_mais),
              if (_mais)
                Center(
                  child: _buscando
                      ? Padding(padding: const EdgeInsets.all(12), child: CircularProgressIndicator(color: c.b(500)))
                      : BotaoPilula(texto: 'Ver dias anteriores', onTap: () => _buscar(_pagina + 1)),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class _Lendo extends StatelessWidget {
  const _Lendo(this.livros);
  final List<LivroResumo> livros;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return Cartao(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Icon(Icons.menu_book_outlined, size: 20, color: c.b(600)),
                const SizedBox(width: 8),
                Text('${livros.length} lendo', style: estiloTitulo(context, 18)),
              ],
            ),
          ),
          for (final l in livros)
            InkWell(
              onTap: () => abrirLivro(context, l.doc),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.s(100)))),
                child: Row(
                  children: [
                    Capa(livro: l, largura: 56),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.titulo, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloTitulo(context, 16, forte: true)),
                          if (l.sincronizadoTexto case final s?) Text(s, style: estiloPequeno(context)),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(child: BarraProgresso(valor: l.percentual ?? 0)),
                              SizedBox(width: 40, child: Text(pct(l.percentual), textAlign: TextAlign.right, style: estiloMono(context, 12, cor: c.b(600)))),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: c.s(400)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A day on the timeline: a dot, a dashed line down to the next day, and
/// one row per book.
class _Dia extends StatelessWidget {
  const _Dia(this.dia, {required this.ultimo});
  final DiaDaLinha dia;
  final bool ultimo;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                const SizedBox(height: 6),
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(color: c.b(500), shape: BoxShape.circle, border: Border.all(color: c.pagina, width: 2)),
                ),
                if (!ultimo)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: CustomPaint(painter: _Tracejado(c.s(200)), child: const SizedBox(width: 2)),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(dia.rotulo, style: estiloTitulo(context, 16, forte: true)),
                  const SizedBox(height: 12),
                  for (final ev in dia.eventos) _EventoLinha(ev),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EventoLinha extends StatelessWidget {
  const _EventoLinha(this.ev);
  final Evento ev;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    return GestureDetector(
      onTap: () => abrirLivro(context, ev.doc),
      child: Cartao(
        margem: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Capa(livro: LivroResumo(doc: ev.doc, titulo: ev.titulo), largura: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(ev.titulo, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context, tamanho: 14, peso: FontWeight.w600, cor: c.s(900))),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (ev.terminado) ...[Icon(Icons.check_circle, size: 14, color: c.b(600)), const SizedBox(width: 4)],
                      Expanded(child: Text(ev.texto, style: estiloPequeno(context, cor: ev.terminado ? c.b(700) : null))),
                    ],
                  ),
                  if (ev.detalhe case final d?) Text(d, style: estiloMono(context, 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tracejado extends CustomPainter {
  const _Tracejado(this.cor);
  final Color cor;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = cor
      ..strokeWidth = 2;
    for (var y = 0.0; y < size.height; y += 8) {
      canvas.drawLine(Offset(size.width / 2, y), Offset(size.width / 2, (y + 4).clamp(0, size.height)), p);
    }
  }

  @override
  bool shouldRepaint(_Tracejado old) => old.cor != cor;
}
