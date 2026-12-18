import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/models/cliente.dart';
import 'package:gestor/models/venda.dart';

Venda _venda(String canal, String? statusPagamento, {String metodo = 'Cartão de Crédito'}) => Venda(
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
      valorEntrega: 0,
      entregaSelecionada: '',
      valorTotal: 100,
      valorPago: 100,
      troco: 0,
      metodoPagamento: metodo,
      totalItens: 1,
      itens: const [],
      custoTotal: 0,
      lucroTotal: 0,
      status: StatusPedido.preparando,
      canalVenda: canal,
      statusPagamento: statusPagamento,
    );

void main() {
  test('99Food pago mostra que já foi pago pela 99 (18/12)', () {
    expect(_venda('99food', 'pago').resumoFormaPagamento,
        'Cartão de Crédito — já pago pelo 99Food, NÃO cobrar');
  });

  test('99Food em dinheiro com entrega da loja (pendente) mostra cobrar na entrega', () {
    expect(_venda('99food', 'pendente', metodo: 'Dinheiro').resumoFormaPagamento, 'Dinheiro — cobrar na entrega');
  });

  test('iFood pago continua mostrando iFood', () {
    expect(_venda('ifood', 'pago', metodo: 'Pix').resumoFormaPagamento, 'Pix — já pago pelo iFood, NÃO cobrar');
  });

  test('loja física não ganha sufixo de plataforma', () {
    expect(_venda('loja', 'pago', metodo: 'Pix').resumoFormaPagamento, 'Pix');
  });
}
