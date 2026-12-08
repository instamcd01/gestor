import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/post_social.dart';
import 'package:gestor/widgets/imagens_post_social.dart';

Map<String, dynamic> _linha(String canal, String midia, {List<String>? extra}) => {
      'id': canal,
      'grupo_id': 'g',
      'canal': canal,
      'status': 'aprovado',
      'titulo': 'Post',
      'midia_url': midia,
      'midia_tipo': 'imagem',
      'midias_extra': extra,
      'agendado_para': '2026-12-08T18:00:00Z',
    };

void main() {
  test('carrossel: capa do feed e as outras na ordem', () {
    final p = PostSocial.agrupar([
      _linha('stories', 'story.jpg'),
      _linha('feed', '1.jpg', extra: ['2.jpg', '3.jpg']),
    ]).single;
    expect(p.imagens, ['1.jpg', '2.jpg', '3.jpg']);
  });

  test('post comum: uma imagem só', () {
    expect(PostSocial.agrupar([_linha('feed', '1.jpg')]).single.imagens, ['1.jpg']);
  });

  testWidgets('setas andam no carrossel e avisam a imagem da tela', (t) async {
    final vistas = <String>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 170, // célula estreita da aprovação em lote
          height: 340,
          child: ImagensPostSocial(const ['http://x/1.jpg', 'http://x/2.jpg'], onTrocar: vistas.add),
        ),
      ),
    ));
    expect(find.text('1 de 2'), findsOneWidget);
    await t.tap(find.byTooltip('Próxima imagem'));
    await t.pump();
    expect(find.text('2 de 2'), findsOneWidget);
    await t.tap(find.byTooltip('Próxima imagem'), warnIfMissed: false);
    await t.pump();
    await t.tap(find.byTooltip('Imagem anterior'));
    await t.pump();
    expect(find.text('1 de 2'), findsOneWidget);
    expect(vistas, ['http://x/2.jpg', 'http://x/1.jpg']);
  });
}
