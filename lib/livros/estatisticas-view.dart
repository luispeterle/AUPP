import 'package:flutter/material.dart';

import 'calendario-leitura.dart';
import 'compartilhar-livros.dart';
import 'graficos-livros.dart';
import 'livro-page.dart';
import 'livros-api.dart';
import 'livros-comum.dart';
import 'livros-tema.dart';

/// The panel's Stats (`Stats.jsx`): "Visão geral" and "Linha do tempo".
class EstatisticasView extends StatefulWidget {
  const EstatisticasView({
    super.key,
    this.carregar,
    this.carregarDia,
    this.carregarLinha,
    this.carregarCompartilhar,
    this.edicoes = const EdicoesLivros(),
  });

  final Future<Estatisticas> Function(String escala, int voltar)? carregar;

  /// The summary of a day ("AAAA-MM-DD"), today when null.
  final Future<DiaDeLeitura> Function(String? dia)? carregarDia;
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
          carregarDia: widget.carregarDia ?? LivrosApi.dia,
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

/// Overview: the day on top, then the general summary, the calendar (a tap
/// there shows that day on top) and the rest. A new calendar scale, period or
/// day asks again, but the page stays in place with the old numbers until the
/// new ones arrive.
class _VisaoGeral extends StatefulWidget {
  const _VisaoGeral({required this.carregar, required this.carregarDia, required this.cabecalho, required this.padding, required this.edicoes});
  final Future<Estatisticas> Function(String escala, int voltar) carregar;
  final Future<DiaDeLeitura> Function(String? dia) carregarDia;
  final List<Widget> cabecalho;
  final EdgeInsets padding;
  final EdicoesLivros edicoes;

  @override
  State<_VisaoGeral> createState() => _VisaoGeralState();
}

class _VisaoGeralState extends State<_VisaoGeral> {
  final _rolagem = ScrollController();
  Estatisticas? _e;
  bool _buscando = true;
  String _escala = 'ano';
  int _voltar = 0;
  DiaDeLeitura? _dia;
  bool _buscandoDia = true;

  /// The day asked for; null is today.
  String? _diaPedido;

  @override
  void initState() {
    super.initState();
    _buscar();
    _buscarDia();
  }

  @override
  void dispose() {
    _rolagem.dispose();
    super.dispose();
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

  Future<void> _buscarDia() async {
    final pedido = _diaPedido;
    setState(() => _buscandoDia = true);
    DiaDeLeitura? novo;
    try {
      novo = await widget.carregarDia(pedido);
    } catch (_) {
      novo = null;
    }
    if (!mounted || pedido != _diaPedido) return;
    setState(() {
      _buscandoDia = false;
      if (novo != null && novo.situacao == Situacao.ok) _dia = novo;
    });
  }

  void _irPara(String? dia, {bool subir = false}) {
    _diaPedido = dia;
    _buscarDia();
    if (subir && _rolagem.hasClients) {
      _rolagem.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
  }

  Future<void> _atualizar() => Future.wait([_buscar(), _buscarDia()]);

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
        children: [...widget.cabecalho, SemDados(situacao: e?.situacao ?? Situacao.foraDoAr, onTentar: _atualizar)],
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
      onRefresh: _atualizar,
      color: c.b(500),
      child: ListView(
        controller: _rolagem,
        padding: widget.padding,
        children: [
          ...widget.cabecalho,
          if (_dia case final d?)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: AnimatedOpacity(
                opacity: _buscandoDia ? 0.5 : 1,
                duration: const Duration(milliseconds: 150),
                child: CartaoDia(d, onIr: _irPara),
              ),
            ),
          if (e.resumo.isNotEmpty) ...[
            const TituloSecao('Resumo geral'),
            const SizedBox(height: 2),
            Text('Totais desde o começo, salvo onde diz o período', style: estiloPequeno(context)),
            const SizedBox(height: 12),
            Blocos(e.resumo, colunas: largo ? 5 : 2),
          ],
          AnimatedOpacity(
            opacity: _buscando ? 0.5 : 1,
            duration: const Duration(milliseconds: 150),
            child: CalendarioLeitura(
              calendario: e.calendario,
              selecionado: _dia?.dia,
              onDia: (dia) => _irPara(dia, subir: true),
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

/// The day's summary: ◀ ▶ walk a day, "Hoje" comes back; each book opens.
class CartaoDia extends StatelessWidget {
  const CartaoDia(this.dia, {super.key, required this.onIr});
  final DiaDeLeitura dia;

  /// Go to a day ("AAAA-MM-DD"); null is today.
  final void Function(String? dia) onIr;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final d = dia;
    Widget numero(String valor, String rotulo) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(valor, style: estiloTitulo(context, 26, forte: true)),
        Text(rotulo, style: estiloPequeno(context)),
      ],
    );
    return Cartao(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(d.rotulo, style: estiloTitulo(context, 20, forte: true)),
                    if (d.rotulo != d.data) Text(d.data, style: estiloPequeno(context)),
                  ],
                ),
              ),
              if (!d.hoje)
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: c.b(600)),
                  onPressed: () => onIr(null),
                  child: const Text('Hoje'),
                ),
              IconButton(
                tooltip: 'Dia anterior',
                onPressed: d.anterior == null ? null : () => onIr(d.anterior),
                icon: Icon(Icons.chevron_left, color: c.s(600)),
              ),
              IconButton(
                tooltip: 'Dia seguinte',
                onPressed: d.seguinte == null ? null : () => onIr(d.seguinte),
                icon: Icon(Icons.chevron_right, color: c.s(600)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 32,
            runSpacing: 8,
            children: [
              if (d.tempo case final t?) numero(t, 'tempo lido'),
              numero('${d.paginas}', d.paginas == 1 ? 'página' : 'páginas'),
            ],
          ),
          if (d.livros.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('Nenhuma leitura neste dia', style: estiloPequeno(context, tamanho: 14)),
            )
          else ...[
            const SizedBox(height: 8),
            for (final l in d.livros) _LivroDoDia(l),
          ],
        ],
      ),
    );
  }
}

class _LivroDoDia extends StatelessWidget {
  const _LivroDoDia(this.livro);
  final LivroDoDia livro;

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final l = livro;
    final detalhe = [if (l.paginas > 0) '${l.paginas} ${l.paginas == 1 ? 'página' : 'páginas'}', ?l.trecho].join(' · ');
    // "Outras leituras" (no doc): time of books outside the library, without a page to open.
    final temLivro = l.doc.isNotEmpty;
    return InkWell(
      onTap: temLivro ? () => abrirLivro(context, l.doc) : null,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: c.s(100)))),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (temLivro)
              Capa(livro: LivroResumo(doc: l.doc, titulo: l.titulo, temCapa: l.temCapa), largura: 40)
            else
              const SizedBox(width: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.titulo, maxLines: 1, overflow: TextOverflow.ellipsis, style: estiloPequeno(context, tamanho: 14, peso: FontWeight.w600, cor: c.s(900))),
                  if (detalhe.isNotEmpty) ...[const SizedBox(height: 2), Text(detalhe, style: estiloPequeno(context))],
                ],
              ),
            ),
            if (l.tempo case final t?) ...[const SizedBox(width: 12), Text(t, style: estiloMono(context, 12, cor: c.b(600)))],
          ],
        ),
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
            Capa(livro: LivroResumo(doc: ev.doc, titulo: ev.titulo, temCapa: ev.temCapa), largura: 44),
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
