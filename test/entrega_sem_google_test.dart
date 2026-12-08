import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/cliente.dart';
import 'package:gestor/providers/auth_provider.dart';
import 'package:gestor/providers/cliente_provider.dart';
import 'package:gestor/providers/zona_entrega_provider.dart';
import 'package:gestor/screens/opcao_entrega_screen.dart';
import 'package:gestor/services/distancia_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _AuthTeste extends AuthProvider {
  @override
  String? get empresaId => 'e1';
}

final _gravacoes = <String>[];

http.Response _json(Object corpo, http.BaseRequest req) =>
    http.Response(jsonEncode(corpo), 200, headers: {'content-type': 'application/json'}, request: req);

Cliente _cliente() => Cliente(
      idCliente: 'c1',
      nome: 'Cliente de Teste',
      celular: '21900000000',
      email: '',
      endereco: 'Rua A',
      numero: '97',
      complemento: '',
      cpf: '',
      observacao: '',
      saldo: 0,
      pets: const [],
    );

/// Abre a tela com o Google respondendo [google] e devolve o que ela
/// entregou ao confirmar.
Future<void> _comTela(
  WidgetTester tester,
  Map<String, dynamic> Function() google,
  Future<void> Function(Map<String, dynamic>? Function() resultado) corpo,
) async {
  tester.view.physicalSize = const Size(1000, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _gravacoes.clear();
  Map<String, dynamic>? resultado;
  await http.runWithClient(() async {
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _AuthTeste()),
        ChangeNotifierProvider(create: (_) => ClientProvider()),
        ChangeNotifierProvider(create: (_) => ZonaEntregaProvider()),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => resultado = await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => OpcaoEntregaScreen(subtotal: 50, clienteInicial: _cliente())),
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await corpo(() => resultado);
  }, () => MockClient((req) async => _json(google(), req)));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost:1',
      anonKey: 'teste',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage()),
      httpClient: MockClient((req) async {
        if (req.method == 'PATCH') _gravacoes.add(req.body);
        if (req.url.path.endsWith('/empresas')) {
          return _json({'endereco': 'Rua da Loja, 1', 'cidade': 'Rio', 'estado': 'RJ', 'cep': '', 'horario_funcionamento': null}, req);
        }
        if (req.url.path.endsWith('/zonas_entrega')) {
          return _json([
            {'id': 'z1', 'nome': '3 a 5km', 'distancia_min_km': 3, 'distancia_max_km': 5, 'valor': 7.99, 'ativo': true},
          ], req);
        }
        if (req.url.path.endsWith('/clientes') && req.url.queryParameters['select'] == 'metadata') {
          return _json({'metadata': {}}, req);
        }
        return _json([], req);
      }),
    );
  });

  test('separa endereço ruim de Google fora, na resposta REST e no erro do navegador', () {
    expect(FalhaRota.doStatus('NOT_FOUND'), FalhaRota.enderecoNaoEncontrado);
    expect(FalhaRota.doStatus('MapsRequestError: DIRECTIONS_ROUTE: ZERO_RESULTS: No route'), FalhaRota.enderecoNaoEncontrado);
    expect(FalhaRota.doStatus('REQUEST_DENIED'), FalhaRota.googleIndisponivel);
    expect(FalhaRota.doStatus('OVER_QUERY_LIMIT'), FalhaRota.googleIndisponivel);
  });

  testWidgets('Google fora: não culpa o endereço e os km digitados liberam a venda sem ir pro cadastro', (tester) async {
    await _comTela(tester, () => {'status': 'REQUEST_DENIED'}, (resultado) async {
      expect(find.textContaining('O Google Maps não respondeu'), findsOneWidget);
      expect(find.textContaining('só falta um endereço válido'), findsNothing);

      await tester.enterText(find.widgetWithText(TextField, 'Distância'), '3,5');
      await tester.tap(find.text('Usar'));
      await tester.pumpAndSettle();
      expect(find.text('Zona: 3 a 5km'), findsOneWidget);
      expect(find.textContaining('vale só nesta venda'), findsOneWidget);

      await tester.tap(find.text('Confirmar Entrega'));
      await tester.pumpAndSettle();
      expect(resultado()!['zona'].nome, '3 a 5km');
      expect((resultado()!['cliente'] as Cliente).rangeDistancia, isNull);
      expect(_gravacoes, isEmpty);
    });
  });

  testWidgets('Tentar de novo calcula quando o Google volta', (tester) async {
    var fora = true;
    await _comTela(
        tester,
        () => fora
            ? {'status': 'REQUEST_DENIED'}
            : {
                'status': 'OK',
                'routes': [
                  {
                    'legs': [
                      {'distance': {'value': 3500}, 'duration': {'value': 720}},
                    ],
                  },
                ],
              }, (_) async {
      fora = false;
      await tester.tap(find.text('Tentar de novo'));
      await tester.pumpAndSettle();
      expect(find.text('Distância: 3.5 km'), findsOneWidget);
      expect(find.text('Zona: 3 a 5km'), findsOneWidget);
      expect(_gravacoes, hasLength(1));
    });
  });

  testWidgets('endereço que o Google não acha continua pedindo pra completar', (tester) async {
    await _comTela(tester, () => {'status': 'NOT_FOUND'}, (_) async {
      expect(find.textContaining('só falta um endereço válido'), findsOneWidget);
      expect(find.text('Tentar de novo'), findsNothing);
      expect(find.text('Completar endereço do cliente'), findsOneWidget);
    });
  });
}
