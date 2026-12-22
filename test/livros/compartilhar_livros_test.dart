// The share cards draw at 1080x1350 with made-up books.
import 'dart:io';

import 'package:aupp/livros/compartilhar-livros.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/livros/livros-tema.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _fontes() async {
  for (final (familia, arquivos) in [
    (FontesLivros.titulo, ['lora-400', 'lora-400-italic', 'lora-600']),
    (FontesLivros.texto, ['inter-400', 'inter-500', 'inter-600']),
    (FontesLivros.mono, ['geist-mono-400', 'geist-mono-500']),
    (FontesLivros.mao, ['caveat-500']),
  ]) {
    final f = FontLoader(familia);
    for (final a in arquivos) {
      f.addFont(
        Future.value(
          ByteData.sublistView(
            File('assets/fonts/livros/$a.ttf').readAsBytesSync(),
          ),
        ),
      );
    }
    await f.load();
  }
}

(int, int) _tamanho(Uint8List png) {
  final d = ByteData.sublistView(png);
  return (d.getUint32(16), d.getUint32(20));
}

/// Saves the card where `AUPP_CARDS` points, to look at it.
void _guardar(String nome, Uint8List png) {
  final pasta = Platform.environment['AUPP_CARDS'];
  if (pasta != null) File('$pasta/$nome.png').writeAsBytesSync(png);
}

const _card = CardCompartilhar(
  situacao: Situacao.ok,
  titulo: '2026 em livros',
  nome: '2026',
  numeros: [
    Bloco('terminados em 2026', '3'),
    Bloco('páginas lidas', '1.234'),
    Bloco('horas lidas', '12'),
    Bloco('dias seguidos', '2'),
  ],
  humores: ['reflective', 'dark'],
  graficoRotulo: 'PÁGINAS POR MÊS',
  barras: [
    (paginas: 10, atual: false),
    (paginas: 0, atual: false),
    (paginas: 40, atual: false),
    (paginas: 0, atual: false),
    (paginas: 0, atual: false),
    (paginas: 0, atual: false),
    (paginas: 90, atual: false),
    (paginas: 5, atual: false),
    (paginas: 0, atual: false),
    (paginas: 0, atual: false),
    (paginas: 120, atual: false),
    (paginas: 60, atual: true),
  ],
);

Calendario _calendario(String escala, int semanas) => Calendario(
  escala: escala,
  voltar: 0,
  rotulo: escala == 'mes' ? 'dezembro de 2026' : 'dez 2025 a dez 2026',
  tituloMao: escala == 'mes' ? 'Meu mês' : 'Meu último ano',
  semanas: [
    for (var s = 0; s < semanas; s++)
      [
        for (var d = 0; d < 7; d++)
          Celula(
            dia: DateTime.utc(
              2026,
              escala == 'mes' ? 11 : 1,
              escala == 'mes' ? 30 : 5,
            ).add(Duration(days: s * 7 + d)).toIso8601String().substring(0, 10),
            nivel: (s * 7 + d) % 9 == 0 ? -1 : (s * 3 + d) % 5,
            semMedida: (s + d) % 11 == 0,
          ),
      ],
  ],
  resumo: const [
    Bloco('dias de leitura', '23'),
    Bloco('páginas lidas', '412'),
    Bloco('dias seguidos', '4'),
  ],
  humores: const ['reflective'],
);

void main() {
  setUpAll(_fontes);

  testWidgets('grifo, estatísticas e calendário saem em 1080x1350', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final grifo = await imagemGrifo(
        citacao: 'O que fazemos por nós mesmos morre conosco; o que fazemos pelos outros e pelo mundo permanece e é imortal.',
        titulo: 'Um livro inventado com título comprido',
        autor: 'Autora Um',
        capitulo: 'Capítulo 1 Armas de influência',
      );
      expect(_tamanho(grifo), (1080, 1350));
      _guardar('grifo', grifo);
      final estatisticas = await imagemEstatisticas(_card, const []);
      expect(_tamanho(estatisticas), (1080, 1350));
      _guardar('estatisticas', estatisticas);
      final mes = await imagemCalendario(_calendario('mes', 5));
      expect(_tamanho(mes), (1080, 1350));
      _guardar('calendario-mes', mes);
      final ano = await imagemCalendario(_calendario('ano', 52));
      _guardar('calendario-ano', ano);
    });
  });

  test('quebra o texto por palavra sem passar da largura', () {
    final linhas = quebrar(
      'um dois três quatro',
      const TextStyle(fontSize: 10),
      60,
    );
    expect(linhas.join(' '), 'um dois três quatro');
    expect(linhas.length, greaterThan(1));
  });

  test('texto do grifo leva título e autora', () {
    expect(
      textoGrifo('Trecho', 'Livro A', 'Autora Um'),
      '“Trecho”\n— Livro A, Autora Um',
    );
    expect(textoGrifo('Trecho', 'Livro A', ''), '“Trecho”\n— Livro A');
  });
}
