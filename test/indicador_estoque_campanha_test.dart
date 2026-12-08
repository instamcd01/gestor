import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/campanha_ativacao.dart';
import 'package:gestor/screens/campanha_detalhe_screen.dart';

ContatoCampanha _contato(num? estoque) => ContatoCampanha.fromSupabase({
      'contato_id': '1',
      'telefone': '5521999999999',
      'produtos_pendentes': ['Ração Golden Fórmula Mini Bits Para Cães Adultos de Porte Pequeno Sabor Carne 15kg'],
      'estoque_ultimo_produto': estoque,
    });

void main() {
  testWidgets('mostra em estoque com a quantidade e sem estoque, em tela estreita', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          IndicadorEstoqueCampanha(contato: _contato(3)),
          IndicadorEstoqueCampanha(contato: _contato(0)),
        ]),
      ),
    ));
    expect(find.textContaining('Em estoque: 3 · Ração Golden'), findsOneWidget);
    expect(find.textContaining('Sem estoque · Ração Golden'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('campanha que não cita produto fica sem indicador, e marcar enviado mantém o estoque', () {
    expect(_contato(null).estoqueUltimoProduto, isNull);
    expect(_contato(2).copyWith(enviadoEm: DateTime(2026, 12, 8)).estoqueUltimoProduto, 2);
  });
}
