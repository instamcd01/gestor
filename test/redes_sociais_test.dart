import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/post_social.dart';
import 'package:gestor/providers/auth_provider.dart';
import 'package:gestor/providers/branding_provider.dart';
import 'package:gestor/providers/produto_provider.dart';
import 'package:gestor/repositories/social_repository.dart';
import 'package:gestor/screens/completar_semana_screen.dart';
import 'package:gestor/screens/post_social_novo_screen.dart';
import 'package:gestor/screens/redes_sociais_screen.dart';
import 'package:gestor/utils/aparar_bordas.dart';
import 'package:gestor/widgets/arte_social_widget.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Auth extends AuthProvider {
  @override
  String? get empresaId => 'e1';
}

/// Linha de posts_conteudo.
Map<String, dynamic> _linha(String grupo, String canal, String status, DateTime quando, {String? erro, String? titulo}) => {
      'id': '$grupo-$canal',
      'grupo_id': grupo,
      'canal': canal,
      'status': status,
      'titulo': titulo ?? 'Post $grupo',
      'midia_tipo': 'imagem',
      'midia_url': null,
      'erro': erro,
      'agendado_para': quando.toUtc().toIso8601String(),
    };

DateTime _em(int dias, [int hora = 11]) {
  final a = DateTime.now();
  return DateTime(a.year, a.month, a.day + dias, hora);
}

final _enviados = <(String, String, dynamic)>[]; // método, tabela, corpo

/// Banco de mentira: nada aqui sai da máquina.
final _servidor = MockClient((req) async {
  final alvo = req.url.pathSegments.last;
  dynamic corpo = [];
  if (req.method != 'GET' && !req.url.path.contains('/rpc/')) {
    final texto = req.headers['content-type']?.contains('json') == true ? jsonDecode(req.body) : null;
    _enviados.add((req.method, req.url.path.contains('/storage/') ? 'storage' : alvo, texto));
    if (req.url.path.contains('/storage/')) corpo = {'Key': 'conteudo-social/x.jpg', 'Id': '1'};
  } else {
    final q = req.url.queryParameters;
    corpo = switch (alvo) {
      'posts_conteudo' when q['formato'] == 'eq.ideia' => [
          {'id': 'i1', 'titulo': 'Filmar a entrega do seu João', 'criado_em': '2026-12-01T10:00:00Z'}
        ],
      'posts_conteudo' when q['select'] == 'tema' => [],
      'posts_conteudo' => [
          _linha('a', 'stories', 'pendente_aprovacao', _em(1), titulo: 'Adiante o seu pedido!'),
          _linha('a', 'status', 'pendente_aprovacao', _em(1), titulo: 'Adiante o seu pedido!'),
          _linha('b', 'stories', 'aprovado', _em(2), titulo: 'Um título bem comprido que não pode estourar a linha do calendário no celular'),
          _linha('c', 'stories', 'erro', _em(-1), erro: 'O Instagram não respondeu.'),
        ],
      'social_config' => [
          {'publicar_ativo': true, 'lembrete_ativo': true, 'hora_padrao': '11:00:00', 'seguidores': 946, 'erro_sincronizacao': null}
        ],
      'social_instagram_posts' => [
          for (var i = 0; i < 3; i++)
            {'tipo': 'reels', 'legenda': 'Reels $i', 'permalink': null, 'publicado_em': _em(-i, 0).toUtc().toIso8601String(), 'curtidas': i, 'comentarios': 0}
        ],
      'empresas' => [
          {'dominio_customizado': 'https://www.lojateste.com.br'}
        ],
      'social_sugerir_produtos' => [
          for (var i = 0; i < 8; i++)
            {'produto_id': 'p$i', 'nome': 'Sachê $i 85g – Marca', 'categoria': i < 5 ? 'Sachês' : 'Petiscos', 'imagem_url': 'http://localhost:1/foto$i.png'}
        ],
      'conteudos_guia' => [
          {'id': 'g1', 'titulo': 'Gato pode comer ração de cachorro?', 'resposta_curta': 'Não como rotina. Gato precisa de taurina na alimentação.'}
        ],
      _ => [],
    };
    if ((req.headers['accept'] ?? '').contains('vnd.pgrst.object')) corpo = (corpo as List).firstOrNull;
  }
  return http.Response.bytes(utf8.encode(jsonEncode(corpo)), 200,
      headers: {'content-type': 'application/json; charset=utf-8'}, request: req);
});

final _raiz = GlobalKey();

Future<void> _montar(WidgetTester tester, Widget tela, Size tamanho) async {
  tester.view.physicalSize = tamanho;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
      ChangeNotifierProvider(create: (_) => BrandingProvider()),
      ChangeNotifierProvider(create: (_) => ProdutoProvider()),
    ],
    child: RepaintBoundary(key: _raiz, child: MaterialApp(debugShowCheckedModeBanner: false, home: tela)),
  ));
  await _esperar(tester);
}

Future<void> _esperar(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Com REDES_FOTOS=<pasta>, guarda a tela pra conferir a olho.
Future<void> _fotografar(WidgetTester tester, String nome) async {
  final pasta = Platform.environment['REDES_FOTOS'];
  if (pasta == null) return;
  await tester.runAsync(() async {
    final imagem = await (_raiz.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage();
    final png = await imagem.toByteData(format: ui.ImageByteFormat.png);
    File('$pasta/$nome.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost:1',
      publishableKey: 'teste',
      httpClient: _servidor,
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage()),
    );
    for (final (familia, arquivo) in [('Baloo2', 'baloo2-800'), ('Nunito', 'nunito-800'), ('Roboto', 'nunito-800')]) {
      final bytes = File('lib/assets/fonts/$arquivo.ttf').readAsBytesSync();
      await (FontLoader(familia)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });
  setUp(_enviados.clear);

  group('constância', () {
    final agora = DateTime(2026, 12, 8, 9);
    test('hoje ainda sem post não quebra a sequência', () {
      expect(diasSeguidos([DateTime(2026, 12, 7, 23, 59), DateTime(2026, 12, 6, 1)], agora), 2);
    });
    test('dois posts no mesmo dia contam um; buraco quebra', () {
      expect(diasSeguidos([DateTime(2026, 12, 8, 8), DateTime(2026, 12, 8, 7), DateTime(2026, 12, 6)], agora), 1);
      expect(diasSeguidos([DateTime(2026, 11, 18)], agora), 0);
    });
    test('dia vazio: erro e só-status não garantem; aprovado e pendente sim', () {
      final posts = PostSocial.agrupar([
        _linha('a', 'stories', 'aprovado', DateTime(2026, 12, 9, 11)),
        _linha('b', 'stories', 'pendente_aprovacao', DateTime(2026, 12, 10, 11)),
        _linha('c', 'stories', 'erro', DateTime(2026, 12, 11, 11)),
        _linha('d', 'status', 'aprovado', DateTime(2026, 12, 12, 11)),
      ]);
      expect(diasVazios(posts, agora).map((d) => d.day), [11, 12, 13, 14, 15]);
    });
  });

  test('linhas do mesmo post viram um só, com a situação que pede atenção', () {
    final p = PostSocial.agrupar([
      _linha('a', 'status', 'avisado', DateTime(2026, 12, 9)),
      _linha('a', 'stories', 'publicado', DateTime(2026, 12, 9)),
    ]).single;
    expect(p.canais.map((c) => c.canal), ['stories', 'status']);
    expect(p.situacao, 'Falta o status');
    expect(p.garanteODia, isTrue);
    expect(p.editavel, isFalse);
  });

  group('sugestões', () {
    Map<String, dynamic> prod(String nome, String cat) =>
        {'produto_id': nome, 'nome': nome, 'categoria': cat, 'imagem_url': 'x'};
    test('alterna categoria, põe dica e deixa remédio e granel de fora', () {
      final s = SocialRepository.montarSugestoes(5, [
        prod('Sachê A – Mars', 'Sachês'),
        prod('Sachê B', 'Sachês'),
        prod('Ração Granel 1kg', 'Ração'),
        prod('Capstar 1 Comprimido', 'Antipulgas Cães'),
        prod('Bifinho', 'Petiscos'),
        prod('Areia', 'Areia'),
      ], [
        {'id': 'g', 'titulo': 'Quanto dura? (e como guardar)', 'resposta_curta': 'Cerca de um mês depois de aberta, bem fechada. Outra frase.'}
      ]);
      expect(s.map((x) => x.texto), ['Sachê A', 'Cerca de um mês depois de aberta, bem fechada. Outra frase.', 'Bifinho', 'Areia', 'Sachê B']);
      expect(s[1].chamada, 'Quanto dura?');
      expect(s[1].tema, 'dica:g');
    });
    test('dica nunca corta frase no meio nem sai com uma palavra só', () {
      expect(SocialRepository.frasesQueCabem('Verdade. ${'palavra ' * 30}fim.'), isNull);
      expect(SocialRepository.frasesQueCabem('Uma frase inteira que cabe na arte. ${'x' * 200}.'), 'Uma frase inteira que cabe na arte.');
    });
    test('sem nada pra sugerir não trava', () => expect(SocialRepository.montarSugestoes(7, [], []), isEmpty));
  });

  test('aparar bordas tira branco e transparente em volta', () {
    final im = img.Image(width: 100, height: 100, numChannels: 4);
    img.fill(im, color: img.ColorRgba8(255, 255, 255, 255));
    img.fillRect(im, x1: 40, y1: 30, x2: 59, y2: 69, color: img.ColorRgba8(200, 0, 0, 255));
    final r = img.decodeImage(apararBordas(img.encodePng(im)))!;
    expect([r.width, r.height], [lessThanOrEqualTo(24), lessThanOrEqualTo(44)]);
    expect(apararBordas(Uint8List.fromList([1, 2, 3])), [1, 2, 3]);
  });

  test('texto branco lê bem em qualquer cor de loja', () {
    for (final c in [const Color(0xFF409BFD), Colors.yellow, Colors.white, Colors.black, Colors.pink]) {
      expect(1.05 / (ArteSocialWidget.corFundo(c).computeLuminance() + 0.05), greaterThanOrEqualTo(4.49));
    }
  });

  for (final formato in FormatoArte.values) {
    testWidgets('arte ${formato.name} não estoura com texto no limite', (tester) async {
      for (final texto in ['Oi', 'palavra comprida ' * 9, 'W' * 60]) {
        await tester.pumpWidget(Center(
          child: ArteSocialWidget(
              formato: formato, chamada: texto.length > 40 ? texto.substring(0, 40) : texto, texto: texto, corMarca: Colors.blue, nomeLoja: 'Loja', site: 'umdominiobemcomprido.com.br'),
        ));
        expect(tester.takeException(), isNull);
      }
    });
  }

  for (final (nome, tamanho) in [('celular', const Size(360, 740)), ('pc', const Size(1200, 800))]) {
    testWidgets('calendário, ideias, resultados e post aberto no $nome', (tester) async {
      await _montar(tester, const RedesSociaisScreen(), tamanho);
      expect(tester.takeException(), isNull);
      expect(find.text('3 dias seguidos postando'), findsOneWidget);
      expect(find.text('1 post esperando seu ok'), findsOneWidget);
      expect(find.text('5 dias vazios na próxima semana'), findsOneWidget);
      await _fotografar(tester, 'calendario_$nome');

      await tester.tap(find.text('Post c'));
      await _esperar(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Tentar de novo em outro horário'), findsOneWidget);
      await tester.tap(find.text('Fechar'));
      await _esperar(tester);

      await tester.tap(find.text('Ideias'));
      await _esperar(tester);
      expect(find.text('Filmar a entrega do seu João'), findsOneWidget);
      await tester.tap(find.text('Resultados'));
      await _esperar(tester);
      expect(find.text('946'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _fotografar(tester, 'resultados_$nome');
    });

    testWidgets('novo recado agenda story e status com a arte no $nome', (tester) async {
      await _montar(tester, PostSocialNovoScreen(quando: _em(1), textoInicial: 'Estamos abertos no domingo'), tamanho);
      await tester.enterText(find.byType(TextField).first, 'Domingo tem!');
      await tester.pump();
      expect(tester.takeException(), isNull);
      await _fotografar(tester, 'novo_$nome');
      await tester.tap(find.textContaining('Agendar pra'));
      await _esperar(tester);
      await _esperar(tester);
      final insercao = _enviados.singleWhere((e) => e.$2 == 'posts_conteudo').$3 as List;
      expect(insercao.map((l) => l['canal']), ['stories', 'status']);
      expect(insercao.map((l) => l['status']).toSet(), {'aprovado'});
      expect(insercao.map((l) => l['grupo_id']).toSet().length, 1);
      expect(insercao.first['midia_url'], contains('/conteudo-social/e1/social/'));
    });
  }

  testWidgets('completar a semana: sem foto o produto fica de fora, a dica entra', (tester) async {
    await _montar(tester, CompletarSemanaScreen(horarios: [_em(1), _em(2), _em(3)]), const Size(360, 740));
    await _esperar(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Agendar 1 story'), findsOneWidget);
    await _fotografar(tester, 'completar');
    await tester.tap(find.text('Agendar 1 story'));
    await _esperar(tester);
    await _esperar(tester);
    final l = (_enviados.singleWhere((e) => e.$2 == 'posts_conteudo').$3 as List).first;
    expect(l['tema'], 'dica:g1');
  });
}
