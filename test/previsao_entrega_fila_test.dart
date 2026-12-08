import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/cliente.dart';
import 'package:gestor/models/venda.dart';
import 'package:gestor/utils/previsao_entrega_utils.dart';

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

void main() {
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
