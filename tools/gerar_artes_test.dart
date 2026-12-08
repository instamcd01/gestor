// Gera artes das redes sociais em lote com o MESMO widget do app.
// Entrada: JSON (lista de {arquivo, formato, tema, chamada, texto, foto?, mascote?}).
// Uso: ARTES_JSON=... ARTES_SAIDA=... ARTES_MARCA=<pasta com mascote.png e nome.png> \
//      ARTES_SITE=... ARTES_LOJA=... ARTES_COR=409BFD flutter test tools/gerar_artes_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/utils/aparar_bordas.dart';
import 'package:gestor/widgets/arte_social_widget.dart';
import 'package:image/image.dart' as img;

void main() {
  final env = Platform.environment;
  testWidgets('gera as artes', (tester) async {
    for (final (familia, arquivo) in [('Baloo2', 'baloo2-800'), ('Nunito', 'nunito-800')]) {
      final bytes = File('lib/assets/fonts/$arquivo.ttf').readAsBytesSync();
      await (FontLoader(familia)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
    Uint8List? ler(String? c) => c == null || !File(c).existsSync() ? null : apararBordas(File(c).readAsBytesSync());
    final marca = env['ARTES_MARCA']!;
    final itens = (jsonDecode(File(env['ARTES_JSON']!).readAsStringSync()) as List).cast<Map<String, dynamic>>();
    for (final i in itens) {
      final formato = FormatoArte.values.byName(i['formato'] ?? 'story');
      tester.view.physicalSize = Size(formato.largura * 3, formato.altura * 3);
      tester.view.devicePixelRatio = 3;
      final chave = GlobalKey();
      final foto = ler(i['foto']), mascote = i['mascote'] == false ? null : ler('$marca/mascote.png'), logo = File('$marca/nome.png').readAsBytesSync();
      if (i['foto'] != null && foto == null) fail('foto não encontrada: ${i['foto']}');
      await tester.pumpWidget(RepaintBoundary(
        key: chave,
        child: ArteSocialWidget(
          formato: formato,
          tema: TemaArte.values.byName(i['tema'] ?? 'marca'),
          corMarca: Color(int.parse('FF${env['ARTES_COR'] ?? '409BFD'}', radix: 16)),
          chamada: i['chamada'],
          texto: i['texto'],
          nomeLoja: env['ARTES_LOJA'] ?? '',
          site: env['ARTES_SITE'],
          foto: foto,
          mascote: mascote,
          logo: logo,
        ),
      ));
      await tester.runAsync(() async {
        for (final b in [foto, mascote, logo]) {
          if (b != null) await precacheImage(MemoryImage(b), chave.currentContext!);
        }
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final caixa = chave.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final imagem = await caixa.toImage(pixelRatio: 3);
        final png = (await imagem.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
        File('${env['ARTES_SAIDA']}/${i['arquivo']}.jpg').writeAsBytesSync(img.encodeJpg(img.decodePng(png)!, quality: 92));
      });
    }
    tester.view.reset();
  }, skip: env['ARTES_JSON'] == null, timeout: const Timeout(Duration(minutes: 10)));
}
