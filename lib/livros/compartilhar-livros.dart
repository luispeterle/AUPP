// Port of crosspoint-sync's shareCard.js and ShareSheet.jsx (app/src), MIT
// License, Copyright (c) 2026 Justin Mitchell. The notice is kept in
// docs/licencas/crosspoint-sync.txt.
import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:aupp/services/app-platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'livros-api.dart';
import 'livros-tema.dart';

// The share cards: a 1080x1350 image (the portrait size feeds prefer) drawn
// with the panel's own fonts and colours, then handed to the share sheet.

const _w = 1080.0;
const _h = 1350.0;
const _pad = 96.0;
const _papel = Color(0xFFF5F4EF);
const _tinta = Color(0xFF292524);
const _suave = Color(0xFF78716C);
const _fraco = Color(0xFFA8A29E);
const _regua = Color(0xFFD6D3D1);
const _marca = Color(0xFF3D6652);
const _marcaSuave = Color(0xFFB3CFC2);
const _marcaRegua = Color(0xFF8FB9A6);
const _tonsDia = [Color(0xFFE7E5DF), Color(0xFFB3CFC2), Color(0xFF8FB9A6), Color(0xFF69917D), Color(0xFF4A7A62)];
const _diasSemana = ['Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb', 'Dom'];
const _meses = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];

TextStyle _lora(double tamanho, {bool forte = false, bool italico = false, Color cor = _tinta}) => TextStyle(
  fontFamily: FontesLivros.titulo,
  fontSize: tamanho,
  fontWeight: forte ? FontWeight.w600 : FontWeight.w400,
  fontStyle: italico ? FontStyle.italic : FontStyle.normal,
  color: cor,
);
TextStyle _inter(double tamanho, {Color cor = _suave}) =>
    TextStyle(fontFamily: FontesLivros.texto, fontSize: tamanho, fontWeight: FontWeight.w500, color: cor);
TextStyle _mono(double tamanho, {Color cor = _fraco}) =>
    TextStyle(fontFamily: FontesLivros.mono, fontSize: tamanho, fontWeight: FontWeight.w400, color: cor);
TextStyle _mao(double tamanho) =>
    TextStyle(fontFamily: FontesLivros.mao, fontSize: tamanho, fontWeight: FontWeight.w500, color: _marca);

TextPainter _medir(String t, TextStyle s) => TextPainter(text: TextSpan(text: t, style: s), textDirection: TextDirection.ltr)..layout();

/// `fillText`: [y] is the alphabetic baseline, as on a canvas.
void _escrever(Canvas c, String t, TextStyle s, double x, double y, {TextAlign alinhar = TextAlign.left}) {
  final tp = _medir(t, s);
  final base = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  final dx = switch (alinhar) {
    TextAlign.right => x - tp.width,
    TextAlign.center => x - tp.width / 2,
    _ => x,
  };
  tp.paint(c, Offset(dx, y - base));
}

/// Lines of [texto] no wider than [largura], word by word (`wrap`).
@visibleForTesting
List<String> quebrar(String texto, TextStyle estilo, double largura) {
  final linhas = <String>[];
  for (final paragrafo in texto.split(RegExp(r'\n+'))) {
    var linha = '';
    for (final palavra in paragrafo.split(RegExp(r'\s+')).where((p) => p.isNotEmpty)) {
      final proxima = linha.isEmpty ? palavra : '$linha $palavra';
      if (linha.isNotEmpty && _medir(proxima, estilo).width > largura) {
        linhas.add(linha);
        linha = palavra;
      } else {
        linha = proxima;
      }
    }
    if (linha.isNotEmpty) linhas.add(linha);
  }
  return linhas;
}

/// Largest size (68 down to 34) whose wrapped quote fits the box; beyond that, truncate (`fitQuote`).
({double tamanho, double altura, List<String> linhas}) _caberCitacao(String texto, double largura, double altura) {
  for (var t = 68.0; t >= 34; t -= 2) {
    final lh = (t * 1.42).roundToDouble();
    final linhas = quebrar(texto, _lora(t, italico: true), largura);
    if (linhas.length * lh <= altura) return (tamanho: t, altura: lh, linhas: linhas);
  }
  const t = 34.0;
  final lh = (t * 1.42).roundToDouble();
  final linhas = quebrar(texto, _lora(t, italico: true), largura).take((altura / lh).floor()).toList();
  if (linhas.isNotEmpty) linhas[linhas.length - 1] = linhas.last.replaceFirst(RegExp(r'\s*\S*$'), '…');
  return (tamanho: t, altura: lh, linhas: linhas);
}

Future<ui.Image?> _imagem(Uint8List? bytes) async {
  if (bytes == null || bytes.isEmpty) return null;
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    return (await codec.getNextFrame()).image;
  } catch (_) {
    return null;
  }
}

Future<ui.Image?> _logo() async {
  try {
    return await _imagem((await rootBundle.load('assets/livros/crosspoint-logo.png')).buffer.asUint8List());
  } catch (_) {
    return null;
  }
}

/// Paper with a faint grain, like the panel's covers.
void _papelComGrao(Canvas c) {
  c.drawRect(const Rect.fromLTWH(0, 0, _w, _h), Paint()..color = _papel);
  final grao = Paint()..color = const Color.fromRGBO(0, 0, 0, 0.035);
  final r = math.Random(7);
  for (var i = 0; i < 9000; i++) {
    c.drawRect(Rect.fromLTWH(r.nextDouble() * _w, r.nextDouble() * _h, 1.5, 1.5), grao);
  }
}

/// The handwritten line at the top, slightly tilted.
void _sobrancelha(Canvas c, String texto) {
  c.save();
  c.translate(_pad, 150);
  c.rotate(-0.02);
  _escrever(c, texto, _mao(44), 0, 0);
  c.restore();
}

/// A cover cropped to fill [r], with its shadow.
void _capa(Canvas c, ui.Image img, Rect r, double raio, {double sombra = 24, double desce = 10, double opacidade = 0.22}) {
  final rr = RRect.fromRectAndRadius(r, Radius.circular(raio));
  c.drawRRect(
    rr.shift(Offset(0, desce)),
    Paint()
      ..color = Color.fromRGBO(0, 0, 0, opacidade)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, sombra / 2),
  );
  c.drawRRect(rr, Paint()..color = Colors.white);
  c.save();
  c.clipRRect(rr);
  final s = math.max(r.width / img.width, r.height / img.height);
  final w = img.width * s, h = img.height * s;
  c.drawImageRect(
    img,
    Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
    Rect.fromLTWH(r.left + (r.width - w) / 2, r.top + (r.height - h) / 2, w, h),
    Paint()..filterQuality = FilterQuality.high,
  );
  c.restore();
}

/// "CrossPoint Sync" with the panel's logo, bottom right.
void _assinatura(Canvas c, ui.Image? logo) {
  final estilo = _inter(26, cor: _fraco);
  _escrever(c, 'CrossPoint Sync', estilo, _w - _pad, _h - 58, alinhar: TextAlign.right);
  if (logo == null) return;
  final lw = _medir('CrossPoint Sync', estilo).width;
  final r = Rect.fromLTWH(_w - _pad - lw - 50, _h - 90, 38, 38);
  c.save();
  c.clipRRect(RRect.fromRectAndRadius(r, const Radius.circular(9)));
  c.drawImageRect(logo, Rect.fromLTWH(0, 0, logo.width.toDouble(), logo.height.toDouble()), r, Paint()..filterQuality = FilterQuality.high);
  c.restore();
}

/// "HUMORES  Aventureiro · Sombrio" under the numbers; the height used.
double _linhaHumores(Canvas c, double y, List<String> humores) {
  if (humores.isEmpty) return 0;
  _escrever(c, 'HUMORES', _mono(22), _pad, y);
  _escrever(c, humores.take(3).join(' · '), _lora(36, forte: true, cor: _marca), _pad, y + 46);
  return 90;
}

/// Paper, the handwritten line, the heading and up to four numbers, [colunas] per row; the numbers' bottom.
double _base(Canvas c, String titulo, List<Bloco> numeros, {int colunas = 2, double topo = 400, String sobrancelha = 'Minha leitura'}) {
  _papelComGrao(c);
  _sobrancelha(c, sobrancelha);
  _escrever(c, titulo, _lora(84, forte: true), _pad, 250);
  final colW = (_w - _pad * 2) / colunas;
  final mostrados = numeros.take(4).toList();
  for (var i = 0; i < mostrados.length; i++) {
    final x = _pad + (i % colunas) * colW;
    final y = topo + (i ~/ colunas) * 170;
    _escrever(c, mostrados[i].valor, _lora(76, forte: true), x, y);
    _escrever(c, mostrados[i].rotulo, _inter(30), x, y + 48);
  }
  return topo + 48 + ((mostrados.length / colunas).ceil() - 1) * 170;
}

Future<Uint8List> _png(void Function(Canvas c) desenhar) async {
  final gravador = ui.PictureRecorder();
  desenhar(Canvas(gravador, const Rect.fromLTWH(0, 0, _w, _h)));
  final img = await gravador.endRecording().toImage(_w.toInt(), _h.toInt());
  final dados = await img.toByteData(format: ui.ImageByteFormat.png);
  return dados!.buffer.asUint8List();
}

/// A clipping's card (`renderCard`): the passage, then the book.
Future<Uint8List> imagemGrifo({required String citacao, required String titulo, String autor = '', String? capitulo, Uint8List? capa}) async {
  final (img, logo) = (await _imagem(capa), await _logo());
  return _png((c) {
    _papelComGrao(c);
    _sobrancelha(c, 'Um trecho para guardar');
    // The passage beside a green rule, with a big opening quote mark just above it.
    const topo = 330.0, fundo = _h - 450, textoX = _pad + 44;
    final q = _caberCitacao(citacao, _w - textoX - _pad, fundo - topo);
    final blocoH = q.linhas.length * q.altura;
    final y0 = topo + math.max(0, (fundo - topo - blocoH) / 2);
    _escrever(c, '“', _lora(240, forte: true, cor: _marcaSuave), _pad - 18, y0 + 40);
    c.drawRect(Rect.fromLTWH(_pad, y0 + q.altura * 0.2, 5, blocoH - q.altura * 0.1), Paint()..color = _marcaRegua);
    for (var i = 0; i < q.linhas.length; i++) {
      _escrever(c, q.linhas[i], _lora(q.tamanho, italico: true), textoX, y0 + (i + 0.78) * q.altura);
    }
    // The book: cover, title, author, chapter.
    c.drawRect(const Rect.fromLTWH(_pad, _h - 380, _w - _pad * 2, 2), Paint()..color = _regua);
    const cx = _pad, cy = _h - 330, cw = 150.0, ch = 225.0;
    if (img != null) {
      _capa(c, img, const Rect.fromLTWH(cx, cy, cw, ch), 10);
    } else {
      c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(cx, cy, cw, ch), const Radius.circular(10)), Paint()..color = const Color(0xFFEBE7DD));
      final linhas = quebrar(titulo, _lora(22, forte: true), cw - 28).take(5).toList();
      for (var i = 0; i < linhas.length; i++) {
        _escrever(c, linhas[i], _lora(22, forte: true), cx + 14, cy + 38 + i * 28);
      }
    }
    const tx = cx + cw + 44;
    const tw = _w - tx - _pad;
    final linhasTitulo = quebrar(titulo, _lora(46, forte: true), tw).take(2).toList();
    for (var i = 0; i < linhasTitulo.length; i++) {
      _escrever(c, linhasTitulo[i], _lora(46, forte: true), tx, cy + 44 + i * 56);
    }
    var y = cy + 44 + linhasTitulo.length * 56;
    if (autor.isNotEmpty) {
      _escrever(c, autor, _inter(32), tx, y + 4);
      y += 50;
    }
    if (capitulo != null && capitulo.isNotEmpty) {
      final cap = capitulo.toUpperCase();
      _escrever(c, cap.length > 40 ? cap.substring(0, 40) : cap, _mono(24), tx, y + 8);
    }
    _assinatura(c, logo);
  });
}

/// The stats card (`renderStatsCard`): numbers, covers, moods and the pages chart.
Future<Uint8List> imagemEstatisticas(CardCompartilhar card, List<Uint8List?> capas) async {
  final logo = await _logo();
  final imagens = [for (final b in capas) await _imagem(b)].whereType<ui.Image>().take(5).toList();
  return _png((c) {
    _base(c, card.titulo, card.numeros);
    final numerosFim = 400 + (math.min(card.numeros.length, 4) / 2).ceil() * 170 + 10;
    final capaTopo = numerosFim + _linhaHumores(c, numerosFim - 10, card.humores);
    // Covers kept compact so the pages chart below gets real height.
    const cw = 130.0, chh = 195.0;
    const vao = (_w - _pad * 2 - cw * 5) / 4;
    for (var i = 0; i < imagens.length; i++) {
      _capa(c, imagens[i], Rect.fromLTWH(_pad + i * (cw + vao), capaTopo, cw, chh), 8, sombra: 18, desce: 8, opacidade: 0.2);
    }
    // Pages per day or month, oldest to newest; the current one in full green.
    final graficoTopo = imagens.isNotEmpty ? capaTopo + chh + 70 : capaTopo + 40;
    final graficoH = _h - 125 - graficoTopo;
    if (graficoH > 60 && card.barras.any((b) => b.paginas > 0)) {
      _escrever(c, card.graficoRotulo, _mono(22), _pad, graficoTopo);
      final maior = card.barras.map((b) => b.paginas).reduce(math.max).clamp(1, 1 << 31);
      final bw = (_w - _pad * 2) / card.barras.length;
      final vaoB = math.min(12.0, bw * 0.3);
      for (var i = 0; i < card.barras.length; i++) {
        final b = card.barras[i];
        final altura = math.max(b.paginas > 0 ? 4.0 : 0.0, (graficoH - 40) * b.paginas / maior);
        if (altura <= 0) continue;
        c.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(_pad + i * bw + vaoB / 2, graficoTopo + graficoH - altura, bw - vaoB, altura),
            Radius.circular(math.min(5, (bw - vaoB) / 2)),
          ),
          Paint()..color = b.atual ? _marca : _marcaRegua,
        );
      }
      c.drawRect(Rect.fromLTWH(_pad, graficoTopo + graficoH + 2, _w - _pad * 2, 2), Paint()..color = _regua);
    }
    _assinatura(c, logo);
  });
}

/// One calendar of the card: shade levels (0-4, -1 read with no amount, null outside) and labels.
typedef _BlocoCalendario = ({List<List<int?>> grade, List<String> topo, List<String> esquerda, List<String> baixo});

/// The calendar's blocks (`ReadingCalendar.share`): a month as weeks in rows, three months as one strip,
/// a year as two stacked half-year strips so the squares stay a readable size.
List<_BlocoCalendario> _blocos(Calendario cal) {
  int? nivel(Celula c) => c.nivel < 0 ? null : (c.semMedida ? -1 : c.nivel.clamp(0, 4));
  if (cal.escala == 'mes') {
    return [(grade: [for (final s in cal.semanas) [for (final c in s) nivel(c)]], topo: _diasSemana, esquerda: const [], baixo: const [])];
  }
  _BlocoCalendario faixa(List<List<Celula>> semanas) => (
    grade: [for (var d = 0; d < 7; d++) [for (final s in semanas) nivel(s[d])]],
    topo: const [],
    esquerda: [for (var d = 0; d < 7; d++) d.isEven ? _diasSemana[d] : ''],
    baixo: [
      for (var i = 0; i < semanas.length; i++)
        if (DateTime.tryParse(semanas[i].first.dia) case final m? when m.day <= 7 || i == 0) _meses[m.month - 1] else '',
    ],
  );
  final semanas = cal.semanas.where((s) => s.length == 7).toList();
  if (cal.escala == 'ano' && semanas.length > 26) {
    return [faixa(semanas.sublist(0, semanas.length - 26)), faixa(semanas.sublist(semanas.length - 26))];
  }
  return [faixa(semanas)];
}

/// The reading days card (`renderCalendarCard`).
Future<Uint8List> imagemCalendario(Calendario cal) async {
  final logo = await _logo();
  final blocos = _blocos(cal);
  return _png((c) {
    final numeros = cal.resumo;
    final numerosFim = _base(c, 'Dias de leitura', numeros, colunas: numeros.length == 4 ? 2 : math.max(1, numeros.length), topo: 440, sobrancelha: cal.tituloMao);
    _escrever(c, cal.rotulo, _mono(28, cor: _suave), _pad, 310);
    bool tem(List<String> Function(_BlocoCalendario b) k) => blocos.any((b) => k(b).any((t) => t.isNotEmpty));
    final labelW = tem((b) => b.esquerda) ? 72.0 : 0.0;
    final topoH = tem((b) => b.topo) ? 46.0 : 0.0;
    final baixoH = tem((b) => b.baixo) ? 46.0 : 0.0;
    const vaoBloco = 40.0;
    final colunas = blocos.map((b) => b.grade.isEmpty ? 0 : b.grade.first.length).fold(0, math.max);
    final linhas = blocos.fold(0, (n, b) => n + b.grade.length);
    if (colunas == 0 || linhas == 0) {
      _assinatura(c, logo);
      return;
    }
    final areaTopo = numerosFim + 90 + _linhaHumores(c, numerosFim + 80, cal.humores);
    final areaW = _w - _pad * 2 - labelW;
    final areaH = _h - 140 - areaTopo - blocos.length * (topoH + baixoH) - (blocos.length - 1) * vaoBloco;
    const folga = 0.14;
    final passo = math.min(areaW / (colunas - folga), areaH / (linhas - blocos.length * folga));
    final lado = passo * (1 - folga);
    final raio = math.max(3.0, lado * 0.16);
    final x0 = _pad + labelW + (areaW - (passo * colunas - passo * folga)) / 2;
    var y = areaTopo;
    for (final b in blocos) {
      final y0 = y + topoH;
      final gradeH = passo * b.grade.length - passo * folga;
      for (var i = 0; i < b.topo.length; i++) {
        if (b.topo[i].isNotEmpty) _escrever(c, b.topo[i], _mono(24), x0 + i * passo + lado / 2, y0 - 18, alinhar: TextAlign.center);
      }
      for (var i = 0; i < b.baixo.length; i++) {
        if (b.baixo[i].isNotEmpty) _escrever(c, b.baixo[i], _mono(24), x0 + i * passo, y0 + gradeH + 36);
      }
      for (var i = 0; i < b.esquerda.length; i++) {
        if (b.esquerda[i].isNotEmpty) _escrever(c, b.esquerda[i], _mono(24), x0 - 18, y0 + i * passo + lado / 2 + 8, alinhar: TextAlign.right);
      }
      for (var r = 0; r < b.grade.length; r++) {
        for (var col = 0; col < b.grade[r].length; col++) {
          final nv = b.grade[r][col];
          if (nv == null) continue;
          final rr = RRect.fromRectAndRadius(Rect.fromLTWH(x0 + col * passo, y0 + r * passo, lado, lado), Radius.circular(raio));
          c.drawRRect(rr, Paint()..color = _tonsDia[nv < 0 ? 0 : nv]);
          if (nv < 0) {
            c.drawRRect(
              rr,
              Paint()
                ..style = PaintingStyle.stroke
                ..color = _tonsDia[3]
                ..strokeWidth = math.max(2, lado * 0.08),
            );
          }
        }
      }
      y = y0 + gradeH + baixoH + vaoBloco;
    }
    _assinatura(c, logo);
  });
}

/// The text that goes with a clipping: “passage” — Title, Author.
String textoGrifo(String citacao, String titulo, String autor) => '“$citacao”\n— $titulo${autor.isEmpty ? '' : ', $autor'}';

/// Opens the share sheet over everything.
Future<void> abrirCompartilhar(BuildContext context, Widget folha) => showModalBottomSheet(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  builder: (_) => Theme(data: Theme.of(context), child: folha),
);

/// The share sheet (`ShareSheet`): a preview of the card, then share it (save it, on the computer).
/// A new [chave] draws the card again.
class FolhaCompartilhar extends StatefulWidget {
  const FolhaCompartilhar({
    super.key,
    required this.titulo,
    required this.chave,
    required this.desenhar,
    required this.arquivo,
    required this.texto,
    this.opcoes,
  });

  final String titulo;
  final Object chave;
  final Future<Uint8List> Function() desenhar;
  final String arquivo;
  final String texto;

  /// Controls above the preview, like the period of the stats card.
  final Widget? opcoes;

  @override
  State<FolhaCompartilhar> createState() => _FolhaCompartilharState();
}

class _FolhaCompartilharState extends State<FolhaCompartilhar> {
  Uint8List? _png;
  String? _aviso;
  bool _erro = false;
  bool _ocupado = false;
  int _vez = 0;

  @override
  void initState() {
    super.initState();
    _gerar();
  }

  @override
  void didUpdateWidget(FolhaCompartilhar antes) {
    super.didUpdateWidget(antes);
    if (antes.chave != widget.chave) _gerar();
  }

  Future<void> _gerar() async {
    final vez = ++_vez;
    setState(() {
      _png = null;
      _aviso = null;
      _erro = false;
    });
    try {
      final png = await widget.desenhar();
      if (mounted && vez == _vez) setState(() => _png = png);
    } catch (_) {
      if (mounted && vez == _vez) {
        setState(() {
          _erro = true;
          _aviso = 'Não deu para gerar a imagem.';
        });
      }
    }
  }

  Future<void> _compartilhar() async {
    final png = _png;
    if (png == null) return;
    setState(() => _ocupado = true);
    String? aviso;
    var erro = false;
    try {
      if (AppPlatform.isLinux) {
        final pasta = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
        final arquivo = File('${pasta.path}/${widget.arquivo}');
        await arquivo.writeAsBytes(png);
        aviso = 'Salva em ${arquivo.path}';
      } else {
        await SharePlus.instance.share(
          ShareParams(files: [XFile.fromData(png, mimeType: 'image/png', name: widget.arquivo)], fileNameOverrides: [widget.arquivo], text: widget.texto),
        );
      }
    } catch (_) {
      (erro, aviso) = (true, 'Não funcionou neste aparelho.');
    }
    if (!mounted) return;
    setState(() {
      _ocupado = false;
      _erro = erro;
      _aviso = aviso;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final png = _png;
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.92, maxWidth: 448),
      decoration: BoxDecoration(color: c.s(50), borderRadius: const BorderRadius.vertical(top: Radius.circular(28))),
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.paddingOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Container(width: 40, height: 6, decoration: BoxDecoration(color: c.s(300), borderRadius: BorderRadius.circular(99)))),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Text(widget.titulo, style: estiloTitulo(context, 20, forte: true))),
                IconButton(onPressed: () => Navigator.of(context).pop(), icon: Icon(Icons.close, color: c.s(500)), tooltip: 'Fechar'),
              ],
            ),
            ?widget.opcoes,
            const SizedBox(height: 16),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 288),
                child: AspectRatio(
                  aspectRatio: 4 / 5,
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: _papel,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 6))],
                    ),
                    child: png == null
                        ? Center(child: _erro ? Icon(Icons.broken_image_outlined, color: c.s(400)) : CircularProgressIndicator(color: c.b(500)))
                        : Image.memory(png, fit: BoxFit.cover, gaplessPlayback: true, semanticLabel: 'Prévia da imagem'),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 56,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: c.b(500),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                onPressed: png == null || _ocupado ? null : _compartilhar,
                icon: Icon(AppPlatform.isLinux ? Icons.download : Icons.ios_share),
                label: Text(AppPlatform.isLinux ? 'Salvar imagem' : 'Compartilhar'),
              ),
            ),
            if (_aviso case final a?) ...[
              const SizedBox(height: 12),
              Text(a, textAlign: TextAlign.center, style: estiloPequeno(context, tamanho: 14, cor: _erro ? Colors.red.shade700 : c.s(600))),
            ],
          ],
        ),
      ),
    );
  }
}

/// The stats card's sheet: the period (Semana, Mês, Ano) and going back.
class FolhaEstatisticas extends StatefulWidget {
  const FolhaEstatisticas({super.key, this.carregar, this.capa});

  final Future<CardCompartilhar> Function(String periodo, int voltar)? carregar;
  final Future<Uint8List?> Function(String doc)? capa;

  @override
  State<FolhaEstatisticas> createState() => _FolhaEstatisticasState();
}

class _FolhaEstatisticasState extends State<FolhaEstatisticas> {
  String _periodo = 'ano';
  int _voltar = 0;
  CardCompartilhar? _card;
  int _vez = 0;

  @override
  void initState() {
    super.initState();
    _buscar();
  }

  Future<void> _buscar() async {
    final vez = ++_vez;
    final carregar = widget.carregar ?? (p, v) => LivrosApi.compartilhar(periodo: p, voltar: v);
    try {
      final card = await carregar(_periodo, _voltar);
      if (mounted && vez == _vez) setState(() => _card = card);
    } catch (_) {
      if (mounted && vez == _vez) setState(() => _card = const CardCompartilhar(situacao: Situacao.foraDoAr));
    }
  }

  void _mudar({String? periodo, int? voltar}) {
    setState(() {
      if (periodo != null) _periodo = periodo;
      _voltar = voltar ?? 0;
    });
    _buscar();
  }

  @override
  Widget build(BuildContext context) {
    final c = CoresLivros.of(context);
    final card = _card;
    final opcoes = Column(
      children: [
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: c.s(200).withValues(alpha: 0.6), borderRadius: BorderRadius.circular(12)),
          child: Row(
            children: [
              for (final (id, nome) in const [('semana', 'Semana'), ('mes', 'Mês'), ('ano', 'Ano')])
                Expanded(
                  child: GestureDetector(
                    onTap: () => _mudar(periodo: id),
                    child: Container(
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _periodo == id ? c.superficie : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: _periodo == id ? const [BoxShadow(color: Color(0x14000000), blurRadius: 2, offset: Offset(0, 1))] : null,
                      ),
                      child: Text(nome, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: _periodo == id ? c.s(900) : c.s(500))),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            IconButton(
              tooltip: 'Anterior',
              onPressed: card?.podeVoltar == true ? () => _mudar(voltar: _voltar + 1) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(child: Text(card?.nome ?? '', textAlign: TextAlign.center, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.s(700)))),
            IconButton(
              tooltip: 'Próximo',
              onPressed: _voltar > 0 ? () => _mudar(voltar: _voltar - 1) : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      ],
    );
    final capa = widget.capa ?? LivrosApi.capa;
    return FolhaCompartilhar(
      titulo: 'Compartilhar estatísticas',
      chave: card ?? 0,
      opcoes: opcoes,
      arquivo: '${card?.titulo ?? 'Leitura'}.png',
      texto: card?.texto ?? '',
      desenhar: () async {
        if (card == null) return Completer<Uint8List>().future;
        if (card.situacao != Situacao.ok) throw StateError('sem dados');
        return imagemEstatisticas(card, [for (final d in card.capas) await capa(d)]);
      },
    );
  }
}
