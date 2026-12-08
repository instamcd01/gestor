import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/cliente.dart';
import 'package:gestor/models/venda.dart';
import 'package:gestor/providers/auth_provider.dart';
import 'package:gestor/providers/branding_provider.dart';
import 'package:gestor/providers/historico_vendas_provider.dart';
import 'package:gestor/screens/fila_pedidos_screen.dart';
import 'package:gestor/utils/previsao_entrega_utils.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Venda _venda({String canal = 'loja', String? tipo, double taxa = 0, String entrega = ''}) => Venda(
      idVenda: '1',
      numeroSequencial: 1,
      cliente: Cliente(
        idCliente: 'c1',
        nome: 'Teste',
        celular: '21999990000',
        email: '',
        endereco: '',
        complemento: '',
        cpf: '',
        observacao: '',
        saldo: 0,
        pets: const [],
      ),
      dataVenda: DateTime.now(),
      subtotal: 100,
      desconto: 0,
      saldoUsado: 0,
      valorEntrega: taxa,
      entregaSelecionada: entrega,
      valorTotal: 100,
      valorPago: 100,
      troco: 0,
      metodoPagamento: 'Pix',
      totalItens: 1,
      itens: const [],
      custoTotal: 0,
      lucroTotal: 0,
      status: StatusPedido.pronto,
      canalVenda: canal,
      tipoEntregaMarketplace: tipo,
    );

class _HistoricoFalso extends HistoricoVendasProvider {
  @override
  Future<void> atualizarFila() async {}
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // A fonte padrão dos testes é bem mais larga que a real e estoura a tela.
    final fonte = File('C:/Windows/Fonts/segoeui.ttf');
    if (fonte.existsSync()) {
      final bytes = fonte.readAsBytesSync();
      await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost:1',
      anonKey: 'teste',
      authOptions: const FlutterAuthClientOptions(localStorage: EmptyLocalStorage()),
    );
  });

  for (final largura in [1200.0, 400.0]) {
    testWidgets('a fila mostra o horário em $largura px', (tester) async {
      tester.view.physicalSize = Size(largura, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final hoje = DateUtils.dateOnly(DateTime.now());
      final fim = hoje.add(const Duration(hours: 23, minutes: 59));
      final ifood = _venda(canal: 'ifood', tipo: 'DELIVERY').copyWith(idVenda: '2', entregaPrevistaFim: fim);
      final loja = _venda(taxa: 8, entrega: 'Até 3 km')
          .copyWith(previsaoEntregaInicio: hoje.add(const Duration(hours: 23, minutes: 30)), previsaoEntregaFim: fim);
      final chave = GlobalKey();
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthProvider()),
          ChangeNotifierProvider(create: (_) => BrandingProvider()),
          ChangeNotifierProvider<HistoricoVendasProvider>(
              create: (_) => _HistoricoFalso()..definirVendasParaTeste([loja, ifood])),
        ],
        child: RepaintBoundary(key: chave, child: const MaterialApp(home: FilaPedidosScreen())),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Entrega: 23:30 às 23:59'), findsWidgets);
      expect(find.text('Entrega até 23:59'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  final agora = DateTime(2026, 12, 8, 14, 30);
  final inicio = DateTime(2026, 12, 8, 15);
  final fim = DateTime(2026, 12, 8, 15, 30);

  test('pedido da loja/site mostra a faixa de horário', () {
    final v = _venda(taxa: 8).copyWith(previsaoEntregaInicio: inicio, previsaoEntregaFim: fim);
    expect(previsaoEntregaNaFila(v, agora), 'Entrega: 15:00 às 15:30');
    expect(previsaoEntregaNaFila(v, DateTime(2026, 12, 9)), 'Entrega: 08/12 15:00 às 15:30');
  });

  test('iFood e 99Food só têm o fim do prazo', () {
    for (final canal in ['ifood', '99food']) {
      final v = _venda(canal: canal, tipo: 'DELIVERY').copyWith(entregaPrevistaFim: fim);
      expect(previsaoEntregaNaFila(v, agora), 'Entrega até 15:30');
    }
  });

  test('econômica mostra só o dia', () {
    final v = _venda(taxa: 8, entrega: 'Entrega econômica').copyWith(modalidadeEntrega: 'economica', previsaoEntregaInicio: inicio, previsaoEntregaFim: DateTime(2026, 12, 10, 14));
    expect(previsaoEntregaNaFila(v, agora), 'Entrega até 10/12');
  });

  test('retirada, agendado e sem previsão não mostram', () {
    expect(previsaoEntregaNaFila(_venda(entrega: 'Retirada na Loja').copyWith(previsaoEntregaFim: fim), agora), isNull);
    expect(previsaoEntregaNaFila(_venda(canal: 'ifood', tipo: 'TAKEOUT').copyWith(entregaPrevistaFim: fim), agora), isNull);
    expect(
        previsaoEntregaNaFila(
            _venda(taxa: 8).copyWith(agendadoManualmente: true, previsaoEntregaInicio: inicio, previsaoEntregaFim: fim), agora),
        isNull);
    expect(previsaoEntregaNaFila(_venda(taxa: 8), agora), isNull);
  });
}
