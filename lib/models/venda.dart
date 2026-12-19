import 'package:gestor/models/cliente.dart';
import 'package:gestor/models/produto.dart';

/// Estados possíveis de um pedido/venda ao longo do ciclo de vida — a
/// coluna `pedidos.status` no banco é texto livre (sem CHECK constraint),
/// então esses valores são a convenção seguida pelo app inteiro.
class StatusPedido {
  static const aguardandoPagamento = 'aguardando_pagamento';
  static const pendente = 'pendente';
  static const preparando = 'preparando';
  static const pronto = 'pronto';
  static const saiuParaEntrega = 'saiu_para_entrega';
  static const entregue = 'entregue';
  static const cancelado = 'cancelado';
  static const aguardandoConciliacao = 'aguardando_conciliacao';

  static const emAndamento = [pendente, preparando, pronto, saiuParaEntrega];

  /// `retirada`: pedido sem entrega — "Pronto" vira "Pronto pra retirar",
  /// que é o que a equipe precisa saber (o cliente vem buscar).
  static String rotulo(String status, {bool retirada = false}) {
    switch (status) {
      case aguardandoPagamento:
        return 'Aguardando pagamento';
      case pendente:
        return 'Pendente';
      case preparando:
        return 'Em preparo';
      case pronto:
        return retirada ? 'Pronto pra retirar' : 'Pronto';
      case saiuParaEntrega:
        return 'Saiu para entrega';
      case entregue:
        return 'Entregue';
      case cancelado:
        return 'Cancelada';
      case aguardandoConciliacao:
        return 'Aguardando conciliação financeira';
      default:
        return status;
    }
  }
}

class Venda {
  final String? idVenda;
  final int? numeroSequencial; // número curto/legível do pedido (ex: #123) — idVenda é o uuid interno
  final Cliente cliente;
  final DateTime dataVenda;

  final double subtotal;          // valor dos produtos antes de frete/desconto
  final double desconto;          // desconto aplicado
  final String? cupomId;          // cupons.id quando o desconto veio de um cupom (não de desconto manual)
  final String? cupomCodigo;      // cupons.codigo via cupons_uso (fonte de verdade do resgate), fallback metadata.cupomCodigo do site
  final String? cupomRegra;       // regra do cupom já formatada pra exibir (ex: "10%" ou "R\$ 5,00")
  final double saldoUsado;
  final double petcashUsado;      // metadata.petcashAplicado — separado do saldoUsado (saldo comum), mesma origem (cashback), teto/validade próprios
  final double valorEntrega;      // frete efetivo
  final String entregaSelecionada; // faixa de entrega ex: '0-2km'

  final double valorTotal;        // subtotal - desconto + frete
  final double valorPago;         // quanto o cliente pagou
  final double troco;             // se pagamento em dinheiro
  final String metodoPagamento;   // forma de pagamento
  final String? bandeiraCartao;   // pedidos.bandeira_cartao — ex: MASTERCARD, VISA; só em pagamento com cartão via marketplace
  final String? codigoAutorizacaoCartao; // pedidos.codigo_autorizacao_cartao — campo cAut da NFe, só em pagamento com cartão via marketplace

  final int totalItens;           // quantidade total de unidades
  final List<ItemVenda> itens;    // lista de produtos da venda

  final double custoTotal;        // soma do custo dos produtos
  final double lucroTotal;        // lucro líquido
  final String observacao;        // observações da venda
  final Map<String, double>? pagamentosDetalhados;
  final String status;            // ver StatusPedido (espelha pedidos.status)
  final String canalVenda;        // 'loja_fisica', 'whatsapp', 'ifood', 'site', etc.
  final String? vendedorId;       // quem registrou a venda — null em pedidos de outras origens (iFood, site)
  final String? motivoCancelamentoCodigo; // pedidos.motivo_cancelamento_codigo — só existe quando cancelada; ver Venda.origemCancelamento
  final String? motivoCancelamentoDescricao; // pedidos.motivo_cancelamento_descricao — texto pronto pra mostrar, quando presente
  final String? canceladoPor; // pedidos.cancelado_por (20/11): cliente | loja | sistema | marketplace — vem do iFood (CANCEL_ORIGIN) e da 99

  // --- Campos específicos de marketplace (iFood), todos opcionais ---
  final String? marketplacePedidoId;    // marketplace_pedidos.id, precisa pra ações que gravam lá
  final String? tipoEntregaMarketplace; // DELIVERY/TAKEOUT/INDOOR (orderType da iFood)
  final String? codigoConfirmacaoStatus; // null/pendente/valido/invalido
  final String? codigoConfirmacaoErro;
  final double? rastreioLatitude;
  final double? rastreioLongitude;
  final DateTime? rastreioEtaEntrega;
  final DateTime? rastreioAtualizadoEm;
  final String? separacaoStatus; // null/separando/finalizada/erro
  final String? separacaoErro;
  final String? numeroExibicaoMarketplace; // "displayId" da iFood, número curto mostrado ao cliente
  final int? pedidosClienteNaPlataforma; // quantos pedidos o cliente já fez na loja segundo a plataforma (iFood: ordersCountOnMerchant)
  final String? telefoneLocalizador; // código de discagem mascarada -- só funciona pra ligar, não WhatsApp
  final DateTime? telefoneLocalizadorExpiraEm;
  final String? codigoRetiradaExibicao; // pickupCode informativo da iFood (não é o código que o lojista digita)
  /// Código de entrega que este cliente já usou e o marketplace aceitou
  /// (clientes.codigos_entrega[canal]); é sempre o mesmo por cliente, então
  /// vira botão de um toque. Pode mudar (cliente trocou de celular).
  final String? codigoEntregaSalvo;
  final String? linkConfirmacaoEntrega; // handover_page_url da 99Food -- entregador/lojista abre pra confirmar com o cliente, sem código
  final String? statusPagamento; // 'pago' (já cobrado pelo marketplace) / 'pendente' (cobrar na entrega)
  final String? mercadoPagoPaymentTypeId; // credit_card/debit_card/bank_transfer — só em pagamento online do site (Mercado Pago)
  final int? mercadoPagoInstallments; // parcelas reais cobradas (diferente de "parcelas" informativas dos métodos na entrega)
  final String? mercadoPagoPaymentId; // id do pagamento na API do Mercado Pago — referência pra consultar/disputar no painel deles
  final String? mercadoPagoRefundId; // id do estorno na API do Mercado Pago, só existe se `estornarPagamentoOnline` já rodou
  final DateTime? mercadoPagoEstornadoEm;
  final double? estornoParcialPendente; // metadata.estornoParcialPendente — diferença de pedido pago online editado (editar_itens_pedido) que ainda não voltou pro cliente
  final double? mercadoPagoTaxa; // quanto o PRÓPRIO Mercado Pago descontou da loja (split direto na conta dela, não é comissão do Gestor)
  final int? parcelasCartao; // parcelas do cartão pago na entrega/retirada (site) — diferente de mercadoPagoInstallments (pagamento online)
  final double? jurosParcelamento; // juros já cobrado e somado no valorTotal, calculado no servidor a partir de empresas.taxas_parcelamento
  final double? custoEmbalagem; // pedidos.custo_embalagem_valor — calculado por calcular_custos_operacionais_pedido() a partir de empresas.custo_embalagem_padrao
  final double? taxaMaquininha; // pedidos.taxa_maquininha_valor — só cartão cobrado na entrega/loja física (não cobre Mercado Pago online nem marketplace)
  final double? impostoVenda; // pedidos.imposto_valor — imposto sobre a venda (empresas.imposto_venda_percentual), null se a loja não configurou
  final double? custoEntregaReal; // pedidos.custo_entrega_valor — custo real de entrega própria (modo fixo/km configurado em empresas), null se retirada/modo ainda não suportado
  final double? taxaComissaoMarketplace; // marketplace_pedidos.taxa_comissao — comissão real cobrada pelo iFood/99Food, calculada por calcular_comissao_marketplace()
  final double? taxaGatewayMarketplace; // marketplace_pedidos.taxa_gateway — taxa de pagamento online do marketplace (ex: 3,5% do contrato do iFood), separada da comissão
  final double? promocaoReembolsadaIfood; // marketplace_pedidos.incentivo_promocional_ifood — quanto do desconto dado ao cliente foi custeado pelo iFood (não pela loja); dinheiro real que a loja recebe de volta, confirmado no Extrato Financeiro como lançamento "Promoção custeada pelo iFood"
  final double? taxaEntregaMarketplace; // marketplace_pedidos.taxa_entrega_marketplace — valor da entrega cobrado do cliente (repassado à loja, não é mais descontado do lucro — ver Venda.lucroLiquidoReal)
  final double? taxaEntregaPagaMarketplace; // marketplace_pedidos.taxa_entrega_paga — quanto o cliente REALMENTE pagou de entrega; 0 com taxaEntregaMarketplace>0 = frete grátis (ver Venda.freteGratisIfood)
  final double? custoPromocaoPropriaIfood; // marketplace_pedidos.incentivo_promocional_loja — quanto do desconto (normalmente o frete grátis) a própria loja bancou, não o iFood; informativo, não entra no cálculo de lucro (já embutido em valorTotal)
  final double? custoPromocaoExterna; // marketplace_pedidos.incentivo_promocional_external — quanto do desconto foi custeado por um patrocinador externo (ex: marca do produto), sale.benefits.benefits[].sponsorships[] name=EXTERNAL
  final double? custoPromocaoRede; // marketplace_pedidos.incentivo_promocional_chain — quanto do desconto foi custeado pela rede/grupo de lojas, sponsorships[] name=CHAIN
  final double? taxaServicoCliente; // taxa que a iFood cobra do cliente (receita da iFood, não da loja)
  final String? campanhaMarketplace; // nome da campanha/cupom aplicado (order.benefits[0].campaign.name)
  final String? cupomMarketplace; // id do cupom/campanha (order.benefits[0].campaign.id)
  final String? politicaSubstituicao; // order.picking.replacementOptions - se o cliente autoriza substituir item em falta
  final String? entregadorTipo; // order.delivery.deliveredBy - MERCHANT (loja entrega) ou IFOOD (só aí existe rastreio)
  final bool agendado;
  final DateTime? entregaPrevistaInicio; // início da janela prometida, só quando agendado
  final DateTime? entregaPrevistaFim; // fim da janela (agendado) ou estimativa única (pedido imediato)

  // Previsão de entrega/retirada em previsaoEntregaInicio/Fim abaixo —
  // pra pedido imediato é calculada pela LOJA (zona de entrega + hora do
  // pedido); pra pedido com agendadoManualmente=true é a janela escolhida
  // explicitamente (pelo cliente no checkout do site, ou pelo vendedor no
  // app pra pedido por telefone/WhatsApp), gravada nas mesmas duas colunas
  // (por finalizar_pedido_site no site, por registrar_pedido_completo no
  // app). Só existe pra pedidos com checkout do app (loja física/WhatsApp/
  // site) — pedidos iFood ainda não têm endereço/coordenadas suficientes
  // pra calcular a zona, e usam agendado/entregaPrevista* (acima) em vez disso.
  final bool agendadoManualmente;
  final DateTime? previsaoEntregaInicio;
  final DateTime? previsaoEntregaFim;

  /// 'expressa'/'economica'/'agendada' — só vem preenchido em pedido do
  /// site (ver `finalizar_pedido_site`); pedido criado no app (loja
  /// física/WhatsApp) não grava essa chave, então vem `null` mesmo sendo
  /// imediato — nesse caso trata-se como 'expressa' (ver `Venda.modalidade`).
  final String? modalidadeEntrega;

  /// Venda de balcão: o cliente está na loja e leva o produto na hora —
  /// nasce entregue e paga, não entra na Fila. Retirada (cliente vem buscar
  /// depois, ex: pediu pelo WhatsApp) também não tem entrega, mas passa pela
  /// Fila com prazo de separação. Gravado em `metadata.modalidade` ('balcao'/
  /// 'retirada'/'entrega'); vendas anteriores a 17/11 não têm a chave.
  final bool balcao;

  Venda({
    this.idVenda,
    this.numeroSequencial,
    required this.cliente,
    required this.dataVenda,
    required this.subtotal,
    required this.desconto,
    this.cupomId,
    this.cupomCodigo,
    this.cupomRegra,
    required this.saldoUsado,
    this.petcashUsado = 0,
    required this.valorEntrega,
    required this.entregaSelecionada,
    required this.valorTotal,
    required this.valorPago,
    required this.troco,
    required this.metodoPagamento,
    this.bandeiraCartao,
    this.codigoAutorizacaoCartao,
    required this.totalItens,
    required this.itens,
    required this.custoTotal,
    required this.lucroTotal,
    this.observacao = '',
    this.pagamentosDetalhados,
    this.status = StatusPedido.entregue,
    this.canalVenda = 'loja_fisica',
    this.vendedorId,
    this.motivoCancelamentoCodigo,
    this.motivoCancelamentoDescricao,
    this.canceladoPor,
    this.marketplacePedidoId,
    this.tipoEntregaMarketplace,
    this.codigoConfirmacaoStatus,
    this.codigoConfirmacaoErro,
    this.rastreioLatitude,
    this.rastreioLongitude,
    this.rastreioEtaEntrega,
    this.rastreioAtualizadoEm,
    this.separacaoStatus,
    this.separacaoErro,
    this.numeroExibicaoMarketplace,
    this.pedidosClienteNaPlataforma,
    this.telefoneLocalizador,
    this.telefoneLocalizadorExpiraEm,
    this.codigoRetiradaExibicao,
    this.codigoEntregaSalvo,
    this.linkConfirmacaoEntrega,
    this.statusPagamento,
    this.mercadoPagoPaymentTypeId,
    this.mercadoPagoInstallments,
    this.mercadoPagoPaymentId,
    this.mercadoPagoRefundId,
    this.mercadoPagoEstornadoEm,
    this.mercadoPagoTaxa,
    this.estornoParcialPendente,
    this.parcelasCartao,
    this.jurosParcelamento,
    this.custoEmbalagem,
    this.taxaMaquininha,
    this.custoEntregaReal,
    this.impostoVenda,
    this.taxaComissaoMarketplace,
    this.taxaGatewayMarketplace,
    this.promocaoReembolsadaIfood,
    this.taxaEntregaMarketplace,
    this.taxaEntregaPagaMarketplace,
    this.custoPromocaoPropriaIfood,
    this.custoPromocaoExterna,
    this.custoPromocaoRede,
    this.taxaServicoCliente,
    this.campanhaMarketplace,
    this.cupomMarketplace,
    this.politicaSubstituicao,
    this.entregadorTipo,
    this.agendado = false,
    this.entregaPrevistaInicio,
    this.entregaPrevistaFim,
    this.agendadoManualmente = false,
    this.previsaoEntregaInicio,
    this.previsaoEntregaFim,
    this.modalidadeEntrega,
    this.balcao = false,
  });

  /// Sempre usar isso pra atualizar campos localmente (ex: status após
  /// cancelamento) em vez de reconstruir `Venda(...)` na mão — um
  /// construtor manual esquece silenciosamente qualquer campo novo
  /// (todos têm default/nullable, então compila mesmo incompleto), o que
  /// já causou um bug real: cancelar uma venda de marketplace resetava
  /// `canalVenda` pra 'loja_fisica' e apagava rastreio/código de
  /// confirmação/link de entrega da tela, mesmo a venda continuando
  /// corretamente marcada como cancelada no banco.
  Venda copyWith({
    String? idVenda,
    int? numeroSequencial,
    Cliente? cliente,
    DateTime? dataVenda,
    double? subtotal,
    double? desconto,
    String? cupomId,
    String? cupomCodigo,
    String? cupomRegra,
    double? saldoUsado,
    double? petcashUsado,
    double? valorEntrega,
    String? entregaSelecionada,
    double? valorTotal,
    double? valorPago,
    double? troco,
    String? metodoPagamento,
    String? bandeiraCartao,
    String? codigoAutorizacaoCartao,
    int? totalItens,
    List<ItemVenda>? itens,
    double? custoTotal,
    double? lucroTotal,
    String? observacao,
    Map<String, double>? pagamentosDetalhados,
    String? status,
    String? canalVenda,
    String? vendedorId,
    String? motivoCancelamentoCodigo,
    String? motivoCancelamentoDescricao,
    String? canceladoPor,
    String? marketplacePedidoId,
    String? tipoEntregaMarketplace,
    String? codigoConfirmacaoStatus,
    String? codigoConfirmacaoErro,
    double? rastreioLatitude,
    double? rastreioLongitude,
    DateTime? rastreioEtaEntrega,
    DateTime? rastreioAtualizadoEm,
    String? separacaoStatus,
    String? separacaoErro,
    String? numeroExibicaoMarketplace,
    int? pedidosClienteNaPlataforma,
    String? telefoneLocalizador,
    DateTime? telefoneLocalizadorExpiraEm,
    String? codigoRetiradaExibicao,
    String? codigoEntregaSalvo,
    String? linkConfirmacaoEntrega,
    String? statusPagamento,
    String? mercadoPagoPaymentTypeId,
    int? mercadoPagoInstallments,
    String? mercadoPagoPaymentId,
    String? mercadoPagoRefundId,
    DateTime? mercadoPagoEstornadoEm,
    double? mercadoPagoTaxa,
    double? estornoParcialPendente,
    int? parcelasCartao,
    double? jurosParcelamento,
    double? custoEmbalagem,
    double? taxaMaquininha,
    double? custoEntregaReal,
    double? impostoVenda,
    double? taxaComissaoMarketplace,
    double? taxaGatewayMarketplace,
    double? promocaoReembolsadaIfood,
    double? taxaEntregaMarketplace,
    double? taxaEntregaPagaMarketplace,
    double? custoPromocaoPropriaIfood,
    double? custoPromocaoExterna,
    double? custoPromocaoRede,
    double? taxaServicoCliente,
    String? campanhaMarketplace,
    String? cupomMarketplace,
    String? politicaSubstituicao,
    String? entregadorTipo,
    bool? agendado,
    DateTime? entregaPrevistaInicio,
    DateTime? entregaPrevistaFim,
    bool? agendadoManualmente,
    DateTime? previsaoEntregaInicio,
    DateTime? previsaoEntregaFim,
    String? modalidadeEntrega,
    bool? balcao,
  }) {
    return Venda(
      idVenda: idVenda ?? this.idVenda,
      numeroSequencial: numeroSequencial ?? this.numeroSequencial,
      cliente: cliente ?? this.cliente,
      dataVenda: dataVenda ?? this.dataVenda,
      subtotal: subtotal ?? this.subtotal,
      desconto: desconto ?? this.desconto,
      cupomId: cupomId ?? this.cupomId,
      cupomCodigo: cupomCodigo ?? this.cupomCodigo,
      cupomRegra: cupomRegra ?? this.cupomRegra,
      saldoUsado: saldoUsado ?? this.saldoUsado,
      petcashUsado: petcashUsado ?? this.petcashUsado,
      valorEntrega: valorEntrega ?? this.valorEntrega,
      entregaSelecionada: entregaSelecionada ?? this.entregaSelecionada,
      valorTotal: valorTotal ?? this.valorTotal,
      valorPago: valorPago ?? this.valorPago,
      troco: troco ?? this.troco,
      metodoPagamento: metodoPagamento ?? this.metodoPagamento,
      bandeiraCartao: bandeiraCartao ?? this.bandeiraCartao,
      codigoAutorizacaoCartao: codigoAutorizacaoCartao ?? this.codigoAutorizacaoCartao,
      totalItens: totalItens ?? this.totalItens,
      itens: itens ?? this.itens,
      custoTotal: custoTotal ?? this.custoTotal,
      lucroTotal: lucroTotal ?? this.lucroTotal,
      observacao: observacao ?? this.observacao,
      pagamentosDetalhados: pagamentosDetalhados ?? this.pagamentosDetalhados,
      status: status ?? this.status,
      canalVenda: canalVenda ?? this.canalVenda,
      vendedorId: vendedorId ?? this.vendedorId,
      motivoCancelamentoCodigo: motivoCancelamentoCodigo ?? this.motivoCancelamentoCodigo,
      motivoCancelamentoDescricao: motivoCancelamentoDescricao ?? this.motivoCancelamentoDescricao,
      canceladoPor: canceladoPor ?? this.canceladoPor,
      marketplacePedidoId: marketplacePedidoId ?? this.marketplacePedidoId,
      tipoEntregaMarketplace: tipoEntregaMarketplace ?? this.tipoEntregaMarketplace,
      codigoConfirmacaoStatus: codigoConfirmacaoStatus ?? this.codigoConfirmacaoStatus,
      codigoConfirmacaoErro: codigoConfirmacaoErro ?? this.codigoConfirmacaoErro,
      rastreioLatitude: rastreioLatitude ?? this.rastreioLatitude,
      rastreioLongitude: rastreioLongitude ?? this.rastreioLongitude,
      rastreioEtaEntrega: rastreioEtaEntrega ?? this.rastreioEtaEntrega,
      rastreioAtualizadoEm: rastreioAtualizadoEm ?? this.rastreioAtualizadoEm,
      separacaoStatus: separacaoStatus ?? this.separacaoStatus,
      separacaoErro: separacaoErro ?? this.separacaoErro,
      numeroExibicaoMarketplace: numeroExibicaoMarketplace ?? this.numeroExibicaoMarketplace,
      pedidosClienteNaPlataforma: pedidosClienteNaPlataforma ?? this.pedidosClienteNaPlataforma,
      telefoneLocalizador: telefoneLocalizador ?? this.telefoneLocalizador,
      telefoneLocalizadorExpiraEm: telefoneLocalizadorExpiraEm ?? this.telefoneLocalizadorExpiraEm,
      codigoRetiradaExibicao: codigoRetiradaExibicao ?? this.codigoRetiradaExibicao,
      codigoEntregaSalvo: codigoEntregaSalvo ?? this.codigoEntregaSalvo,
      linkConfirmacaoEntrega: linkConfirmacaoEntrega ?? this.linkConfirmacaoEntrega,
      statusPagamento: statusPagamento ?? this.statusPagamento,
      mercadoPagoPaymentTypeId: mercadoPagoPaymentTypeId ?? this.mercadoPagoPaymentTypeId,
      mercadoPagoInstallments: mercadoPagoInstallments ?? this.mercadoPagoInstallments,
      mercadoPagoPaymentId: mercadoPagoPaymentId ?? this.mercadoPagoPaymentId,
      mercadoPagoRefundId: mercadoPagoRefundId ?? this.mercadoPagoRefundId,
      mercadoPagoEstornadoEm: mercadoPagoEstornadoEm ?? this.mercadoPagoEstornadoEm,
      mercadoPagoTaxa: mercadoPagoTaxa ?? this.mercadoPagoTaxa,
      estornoParcialPendente: estornoParcialPendente ?? this.estornoParcialPendente,
      parcelasCartao: parcelasCartao ?? this.parcelasCartao,
      jurosParcelamento: jurosParcelamento ?? this.jurosParcelamento,
      custoEmbalagem: custoEmbalagem ?? this.custoEmbalagem,
      taxaMaquininha: taxaMaquininha ?? this.taxaMaquininha,
      custoEntregaReal: custoEntregaReal ?? this.custoEntregaReal,
      impostoVenda: impostoVenda ?? this.impostoVenda,
      taxaComissaoMarketplace: taxaComissaoMarketplace ?? this.taxaComissaoMarketplace,
      taxaGatewayMarketplace: taxaGatewayMarketplace ?? this.taxaGatewayMarketplace,
      promocaoReembolsadaIfood: promocaoReembolsadaIfood ?? this.promocaoReembolsadaIfood,
      taxaEntregaMarketplace: taxaEntregaMarketplace ?? this.taxaEntregaMarketplace,
      taxaEntregaPagaMarketplace: taxaEntregaPagaMarketplace ?? this.taxaEntregaPagaMarketplace,
      custoPromocaoPropriaIfood: custoPromocaoPropriaIfood ?? this.custoPromocaoPropriaIfood,
      custoPromocaoExterna: custoPromocaoExterna ?? this.custoPromocaoExterna,
      custoPromocaoRede: custoPromocaoRede ?? this.custoPromocaoRede,
      taxaServicoCliente: taxaServicoCliente ?? this.taxaServicoCliente,
      campanhaMarketplace: campanhaMarketplace ?? this.campanhaMarketplace,
      cupomMarketplace: cupomMarketplace ?? this.cupomMarketplace,
      politicaSubstituicao: politicaSubstituicao ?? this.politicaSubstituicao,
      entregadorTipo: entregadorTipo ?? this.entregadorTipo,
      agendado: agendado ?? this.agendado,
      entregaPrevistaInicio: entregaPrevistaInicio ?? this.entregaPrevistaInicio,
      entregaPrevistaFim: entregaPrevistaFim ?? this.entregaPrevistaFim,
      agendadoManualmente: agendadoManualmente ?? this.agendadoManualmente,
      previsaoEntregaInicio: previsaoEntregaInicio ?? this.previsaoEntregaInicio,
      previsaoEntregaFim: previsaoEntregaFim ?? this.previsaoEntregaFim,
      modalidadeEntrega: modalidadeEntrega ?? this.modalidadeEntrega,
      balcao: balcao ?? this.balcao,
    );
  }

  bool get pagoPeloMarketplace => statusPagamento == 'pago';

  /// Pago de verdade por um gateway online que não é o iFood (hoje só
  /// Mercado Pago, pelo site) — cobrar de novo na entrega seria cobrança
  /// duplicada. Não usa `ehMarketplace` porque essa venda não veio do
  /// iFood; usa `statusPagamento` (mesmo campo que já alimenta
  /// `pagoPeloMarketplace`), que é preenchido igual pra qualquer canal.
  ///
  /// Exige `mercadoPagoPaymentId` também — só `statusPagamento == 'pago'`
  /// não basta pra dizer "pago online": pedido `loja_fisica` com entrega
  /// também vira 'pago' sozinho quando marcado como entregue (pagamento
  /// presencial confirmado na hora, trigger
  /// `confirmar_pagamento_entrega_loja_fisica`), sem nenhum gateway
  /// envolvido — sem essa checagem, toda venda de entrega do app mostrava
  /// "Já pago online — NÃO cobrar na entrega" e o botão de estornar pelo
  /// Mercado Pago, ambos sem sentido pra um pagamento presencial.
  bool get pagoOnline => !ehMarketplace && statusPagamento == 'pago' && mercadoPagoPaymentId != null;

  /// true = ainda dá pra trocar a forma de pagamento por
  /// `AlterarFormaPagamentoScreen` — vale pra qualquer canal cujo
  /// pagamento é cobrado na entrega/retirada (loja física, WhatsApp, site
  /// "pagar na entrega", iFood/99Food ainda não coletado pelo marketplace),
  /// não só `loja_fisica`. Só fica false quando o dinheiro já passou de
  /// verdade por um gateway (`pagoOnline`, Mercado Pago) ou já foi
  /// confirmado pago pelo próprio marketplace (`ehMarketplace` só cobre
  /// iFood — 99food entra à parte aqui) — nesses casos mudar a forma de
  /// pagamento não corresponde a nenhuma cobrança real, é a mesma regra
  /// aplicada em `alterar_forma_pagamento_pedido` no banco.
  bool get formaPagamentoEditavel =>
      !pagoOnline && !((ehMarketplace || canalVenda == '99food') && pagoPeloMarketplace);

  /// true = essa venda foi cancelada com estorno de verdade pelo Mercado
  /// Pago (ver `VendaRepository.estornarPagamentoOnline`), não só um
  /// cancelamento comum (que nunca chegou a cobrar, nada a devolver).
  bool get estornadoOnline => mercadoPagoEstornadoEm != null;

  /// Enquanto o pedido ainda não está `entregue`+`pago`, `lucroTotal` reflete
  /// só a margem de produto (trigger `atualizar_totais_pedido`, que roda a
  /// cada item inserido/alterado — ver `pedidos.lucro_bruto` no banco,
  /// soma direto de `itens_pedido`, nunca toca em entrega/desconto) — aí
  /// sim faz sentido, além de descontar embalagem, entrega própria,
  /// maquininha, taxa do Mercado Pago e comissão/taxa de marketplace,
  /// **somar a entrega cobrada do cliente e descontar o desconto dado**,
  /// pra mostrar uma estimativa de "quanto sobra de verdade" antes do
  /// pedido fechar.
  ///
  /// Assim que o pedido vira `entregue`+`pago`, o servidor (trigger
  /// `calcular_lucro_pedido`) já SOBRESCREVE `lucroTotal` com o lucro
  /// líquido completo (a partir de `valor_total`, que já inclui entrega e
  /// desconto — produto − esses mesmos custos operacionais e taxas de
  /// marketplace) — somar/descontar de novo aqui contaria tudo 2x.
  /// Bug real encontrado 08/09: pedido iFood de R$200,77 mostrava "Lucro
  /// líquido real" de R$18,83 quando o valor certo era R$43,41 (dupla
  /// subtração da comissão/taxa de gateway/embalagem/entrega).
  /// 2º bug real encontrado 17/09 (pedido do Rodrigo, ainda em andamento):
  /// a entrega cobrada do cliente nunca era somada aqui, só o custo dela
  /// era descontado — pedido de R$9,99 de entrega mostrava R$7,37 de lucro
  /// líquido quando o valor certo era R$17,36 (faltava exatamente os
  /// R$9,99 da entrega, e o desconto também nunca era descontado).
  double get lucroLiquidoReal {
    if (finalizada && statusPagamento == 'pago') return lucroTotal;
    // Entrega feita pela plataforma (99FOOD/IFOOD): o frete é dela e a loja
    // não tem custo de entrega (12/11 — igual ao calcular_lucro_pedido).
    final plataformaEntrega = ehPlataformaDelivery && entregadorTipo != null && entregadorTipo != 'MERCHANT';
    return lucroTotal +
        (plataformaEntrega ? 0 : valorEntrega) -
        desconto -
        (custoEmbalagem ?? 0) -
        (plataformaEntrega ? 0 : (custoEntregaReal ?? 0)) -
        (taxaMaquininha ?? 0) -
        (impostoVenda ?? 0) -
        (mercadoPagoTaxa ?? 0) -
        (ehPlataformaDelivery ? (taxaComissaoMarketplace ?? 0) : 0) -
        (ehPlataformaDelivery ? (taxaGatewayMarketplace ?? 0) : 0) +
        (ehPlataformaDelivery ? (promocaoReembolsadaIfood ?? 0) : 0);
  }

  /// `true` quando o pedido tinha uma taxa de entrega real (`taxaEntregaMarketplace`)
  /// mas o cliente não pagou nada por ela (`taxaEntregaPagaMarketplace == 0`) —
  /// sinal direto do relatório do iFood, sem precisar inferir. Quando a
  /// própria loja bancou esse frete grátis (não o iFood), o custo aparece
  /// em `custoPromocaoPropriaIfood`.
  bool get freteGratisIfood =>
      ehMarketplace && (taxaEntregaMarketplace ?? 0) > 0 && (taxaEntregaPagaMarketplace ?? 0) == 0;

  /// "Pagamento Online" (rótulo genérico gravado no site pra qualquer
  /// meio pago via Mercado Pago) detalhado pra forma real usada — sem
  /// isso o lojista via só "Pagamento Online" e não sabia se foi
  /// crédito/débito/Pix nem quantas parcelas. `null` quando `metodoPagamento`
  /// não é online (nada a detalhar) ou o pagamento é antigo, de antes
  /// dessa informação começar a ser gravada.
  String? get detalheFormaPagamentoOnline {
    switch (mercadoPagoPaymentTypeId) {
      case 'credit_card':
        final parcelas = mercadoPagoInstallments ?? 1;
        return parcelas > 1 ? 'Cartão de crédito parcelado em ${parcelas}x' : 'Cartão de crédito à vista';
      case 'debit_card':
        return 'Cartão de débito';
      case 'bank_transfer':
        return 'Pix (Mercado Pago)';
      default:
        return null;
    }
  }

  /// Valor de cada parcela do cartão pago na entrega/retirada (site) — já
  /// inclui o juros (somado direto em `valorTotal` no servidor). `null`
  /// quando não é parcelado (à vista ou outro método de pagamento).
  double? get valorParcelaCartao =>
      (parcelasCartao != null && parcelasCartao! > 1) ? valorTotal / parcelasCartao! : null;

  bool get telefoneLocalizadorValido =>
      telefoneLocalizador != null &&
      telefoneLocalizador!.isNotEmpty &&
      (telefoneLocalizadorExpiraEm == null || telefoneLocalizadorExpiraEm!.isAfter(DateTime.now()));

  /// Quem efetivamente cancelou — 'cliente'/'sistema'/'loja'. Deduzido de
  /// `motivoCancelamentoCodigo` (não é um campo próprio no banco): os
  /// códigos conhecidos hoje são 'cliente_trocou_forma_pagamento' (cliente,
  /// site), 'pagamento_recusado'/'pagamento_abandonado' (sistema, Mercado
  /// Pago), e tudo mais (estorno pelo lojista, motivos do iFood,
  /// cancelamento manual — 'cancelado_pela_loja' ou o `null` de vendas
  /// canceladas antes dessa distinção existir) cai em 'loja', o caso mais
  /// comum. Só faz sentido quando `cancelada`.
  String? get origemCancelamento {
    if (!cancelada) return null;
    // 20/11: o banco guarda quem cancelou (iFood manda CANCEL_ORIGIN). Antes
    // todo cancelamento do iFood caía em 'loja', mesmo pedido pelo cliente.
    if (canceladoPor != null && canceladoPor!.isNotEmpty) return canceladoPor;
    // Marketplace sem a informação (pedidos antigos): não chutar "loja".
    if (canalVenda == 'ifood' || canalVenda == '99food') return null;
    switch (motivoCancelamentoCodigo) {
      case 'cliente_trocou_forma_pagamento':
        return 'cliente';
      case 'pagamento_recusado':
      case 'pagamento_abandonado':
        return 'sistema';
      default:
        return 'loja';
    }
  }

  /// Texto da forma de pagamento — o mesmo no detalhe do pedido e no painel
  /// da Fila no PC (um lugar só pra não desalinhar).
  String get resumoFormaPagamento {
    // iFood e 99Food (18/12: a 99 mostrava só a forma, e "Cartão de Crédito"
    // sozinho parecia cobrar na entrega). O status vem do webhook da 99:
    // dinheiro com entrega da loja fica 'pendente' até entregar.
    if (ehPlataformaDelivery) {
      return '$metodoPagamento — ${pagoPeloMarketplace ? "já pago pelo $nomePlataforma, NÃO cobrar" : "cobrar na entrega"}';
    }
    if (pagoOnline) {
      // "Pagamento Online" sozinho não dizia se foi crédito/débito/Pix nem
      // quantas parcelas — usa o detalhe real quando disponível (pedidos
      // antigos, de antes dessa informação ser gravada, caem no rótulo
      // genérico mesmo).
      return '${detalheFormaPagamentoOnline ?? metodoPagamento} — já pago, NÃO cobrar na entrega';
    }
    return metodoPagamento;
  }

  bool get cancelada => status == StatusPedido.cancelado;
  bool get finalizada => status == StatusPedido.entregue;
  bool get aguardandoPagamento => status == StatusPedido.aguardandoPagamento;
  bool get emAndamento => StatusPedido.emAndamento.contains(status);

  /// Passou do prazo de entrega. Agendado não atrasa (a janela é escolhida, não
  /// uma promessa de "o quanto antes"), e pedido encerrado já acabou.
  bool atrasadoEm(DateTime agora) {
    if (!emAndamento || agendado || agendadoManualmente || !temEntrega) return false;
    final fim = previsaoEntregaFim;
    return fim != null && agora.isAfter(fim);
  }
  /// Vai até o cliente. `entregaSelecionada` guarda o texto "Retirada na Loja"
  /// na retirada, então só estar preenchido não basta.
  /// Pedido de plataforma (iFood/99Food) não grava `entregaSelecionada`: quem
  /// diz se vai até o cliente é o tipo do pedido, nunca a taxa — taxa R$ 0
  /// (frete grátis da plataforma) fazia o pedido virar "balcão", sem endereço
  /// e sem "saiu para entrega" (14/11, pedido do Wesley).
  bool get temEntrega {
    if (ehPlataformaDelivery && tipoEntregaMarketplace != null) {
      return tipoEntregaMarketplace == 'DELIVERY';
    }
    return valorEntrega > 0 || (entregaSelecionada.isNotEmpty && !retirada);
  }
  bool get ehMarketplace => canalVenda == 'ifood';

  /// Pedido que veio de uma plataforma de delivery (iFood ou 99Food). Usado só
  /// pra EXIBIR dados da plataforma (nº do pedido, quem bancou o desconto);
  /// as ações específicas do iFood continuam em `ehMarketplace`.
  bool get ehPlataformaDelivery => ehMarketplace || canalVenda == '99food';
  String get nomePlataforma => canalVenda == '99food' ? '99Food' : 'iFood';

  /// Trocar/tirar item depois de recebido (editar_itens_pedido): só pedido
  /// em andamento — aguardando pagamento online ainda não tem cobrança
  /// fechada, entregue já saiu, e iFood/99Food só o marketplace altera.
  bool get podeEditarItens =>
      emAndamento && !ehMarketplace && canalVenda != '99food' && canalVenda != 'kyte_historico' && idVenda != null;
  /// Agendar/mudar horário depois de criado (cliente pediu pra receber ou
  /// retirar mais tarde) — iFood/99Food o horário é da plataforma.
  /// Hora de cobrar o cliente: saiu pra entrega, ou retirada pronta (o
  /// cliente vem buscar — retirada nunca passa por "saiu para entrega").
  bool get momentoDeCobrar =>
      status == StatusPedido.saiuParaEntrega || (status == StatusPedido.pronto && !temEntrega);

  bool get podeReagendar => emAndamento && !ehPlataformaDelivery && idVenda != null;

  bool get _pedidoProprioEditavel => idVenda != null && !ehPlataformaDelivery && canalVenda != 'kyte_historico';

  /// Trocar entre entrega e retirada, ou a zona (`alterar_entrega_pedido`):
  /// só antes de sair pra entrega.
  bool get podeTrocarEntrega =>
      _pedidoProprioEditavel &&
      const [StatusPedido.pendente, StatusPedido.preparando, StatusPedido.pronto].contains(status);

  /// Marcar como pago antes da entrega/retirada (ex: Pix antecipado) —
  /// `marcar_pagamento_pedido`. Pago online é do Mercado Pago, não daqui.
  bool get podeMarcarPago => _pedidoProprioEditavel && emAndamento && mercadoPagoPaymentId == null;

  /// Pedido em andamento já pago (antecipado/balcão) — a Fila mostra "não cobrar".
  bool get pagoAntecipado => podeMarcarPago && statusPagamento == 'pago';

  /// Status anteriores pra onde dá pra voltar um pedido marcado por engano
  /// (`voltar_status_pedido`). Entregue → só o dono (o banco confere).
  List<String> get statusAnteriores {
    if (!_pedidoProprioEditavel) return const [];
    final ordem = [
      StatusPedido.pendente,
      StatusPedido.preparando,
      StatusPedido.pronto,
      if (temEntrega) StatusPedido.saiuParaEntrega,
      StatusPedido.entregue,
    ];
    final atual = ordem.indexOf(status);
    return atual <= 0 ? const [] : ordem.sublist(0, atual).reversed.toList();
  }
  bool get temRastreio => rastreioLatitude != null && rastreioLongitude != null;

  /// true = cliente retira na loja (não precisa entrar em rota nenhuma).
  bool get retirada {
    if (ehMarketplace) {
      return tipoEntregaMarketplace != null && tipoEntregaMarketplace != 'DELIVERY';
    }
    if (canalVenda == '99food' && tipoEntregaMarketplace != null) {
      return tipoEntregaMarketplace != 'DELIVERY';
    }
    return entregaSelecionada.isEmpty || entregaSelecionada == 'Retirada na Loja';
  }

  /// Classificação única de "como/quando entregar", pra chip e filtro na
  /// Fila de Pedidos (ver `FilaPedidosScreen`): 'retirada' (não entra em
  /// rota), 'agendada' (janela escolhida — iFood ou manual), 'economica'
  /// (config única da loja, mais barata/lenta, só existe em pedido do
  /// site) ou 'expressa' (default — imediato, zona de distância). Pedido
  /// criado no app (loja física/WhatsApp) nunca grava `modalidadeEntrega`
  /// mesmo sendo imediato, por isso o fallback pra 'expressa'.
  String get modalidade {
    if (retirada) return 'retirada';
    if (agendado || agendadoManualmente) return 'agendada';
    if (modalidadeEntrega == 'economica') return 'economica';
    return 'expressa';
  }

  /// Próximo status no ciclo de vida (pula "saiu para entrega" quando o
  /// pedido é retirada/balcão, sem entrega). Retorna null se já estiver
  /// num estado final (entregue/cancelado).
  ///
  /// "pronto" existe como passo isolado (mesmo pra retirada) porque no
  /// iFood ele dispara o `readyToPickup` que avisa o cliente que o pedido
  /// está pronto — precisa ser um evento distinto de "entregue"/"saiu para
  /// entrega", nunca disparado junto com eles.
  String? get proximoStatus {
    switch (status) {
      case StatusPedido.pendente:
        return StatusPedido.preparando;
      case StatusPedido.preparando:
        return StatusPedido.pronto;
      case StatusPedido.pronto:
        return temEntrega ? StatusPedido.saiuParaEntrega : StatusPedido.entregue;
      case StatusPedido.saiuParaEntrega:
        return StatusPedido.entregue;
      default:
        return null;
    }
  }
}


class ItemVenda {
  final String? id; // itens_pedido.id -- só presente quando reidratado do banco
  final Produto produto;
  final int quantidade;
  final double precoUnitario; // preço de venda aplicado no momento da venda
  final String? observacaoCliente; // ex: "sem cebola" (order.items[].observations da iFood)
  final List<Map<String, dynamic>>? sugestoesSubstituicao; // bag.items[].replacement.list do virtual-bag

  /// Id do KIT (não do componente) que originou este item, quando ele veio
  /// da explosão de um kit em produtos reais (ver `CarrinhoProvider.adicionarKit`)
  /// — null pra item avulso normal. Grava em `itens_pedido.grupo_kit_id`.
  final String? grupoKitId;

  // Custo do produto NO MOMENTO da venda (vem de itens_pedido.custo_unitario
  // ao reidratar do banco). Se não informado, cai pro custo atual do produto
  // — correto só enquanto a venda está sendo montada, nunca pra uma venda
  // já registrada, cujo custo histórico pode diferir do custo atual.
  final double? _custoUnitarioNoMomento;

  ItemVenda({
    this.id,
    required this.produto,
    required this.quantidade,
    required this.precoUnitario,
    this.observacaoCliente,
    this.sugestoesSubstituicao,
    this.grupoKitId,
    double? custoUnitario,
  }) : _custoUnitarioNoMomento = custoUnitario;

  // --- Getters calculados ---
  double get precoTotal => precoUnitario * quantidade;

  double get custoUnitario => _custoUnitarioNoMomento ?? produto.custo;

  double get custoTotal => custoUnitario * quantidade;

  double get lucroUnitario => precoUnitario - custoUnitario;

  double get lucroTotal => (precoUnitario - custoUnitario) * quantidade;

  double get margemPercentual => precoUnitario > 0 ? (lucroUnitario / precoUnitario * 100) : 0.0;
}





