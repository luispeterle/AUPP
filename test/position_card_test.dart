import 'package:aupp/investments/module-cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A coin's quantity has 8 decimals: on a phone it would break in two.
  testWidgets('a long figure stays on one line, smaller', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: PositionCard(
                color: Colors.orange,
                logo: const SizedBox(width: 36),
                title: 'BTC',
                price: 'R\$ 285.643,00',
                figures: [
                  // As the crypto card has it: the number and a pencil.
                  (
                    'Quantidade',
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PositionCard.bold('0,01522874'),
                        const SizedBox(width: 3),
                        const Icon(Icons.edit_outlined, size: 13),
                      ],
                    ),
                  ),
                  ('Valor', PositionCard.bold('R\$ 4.349,98')),
                  ('Resultado', PositionCard.bold('+12,34%')),
                  ('Na carteira', PositionCard.bold('100,00%')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    for (final text in ['0,01522874', 'R\$ 4.349,98']) {
      final paragraph = tester.renderObject<RenderParagraph>(find.text(text));
      // As tall as the text laid out with all the room it wants.
      expect(
        paragraph.size.height,
        lessThanOrEqualTo(
          paragraph.getMinIntrinsicHeight(double.infinity) + 0.5,
        ),
        reason: text,
      );
    }
    expect(tester.takeException(), isNull);
  });
}
