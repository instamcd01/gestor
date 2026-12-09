import 'fornecedor.dart';

/// Um anexo do "espelho" (confirmação do fornecedor) — foto ou PDF enviado
/// na conferência. Guardado como array em `pedidos_compra.anexos_espelho`
/// (jsonb) porque um pedido grande costuma vir em mais de uma imagem.
class AnexoEspelho {
  final String url;
  final String tipo; // 'imagem' | 'pdf'
  final String nomeArquivo;
  final DateTime criadoEm;

  AnexoEspelho({
    required this.url,
    required this.tipo,
    required this.nomeArquivo,
    required this.criadoEm,
  });

  factory AnexoEspelho.fromJson(Map<String, dynamic> json) {
    return AnexoEspelho(
      url: json['url']?.toString() ?? '',
      tipo: json['tipo']?.toString() ?? 'imagem',
      nomeArquivo: json['nome_arquivo']?.toString() ?? '',
      criadoEm: DateTime.parse(json['criado_em'].toString()),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'url': url,
      'tipo': tipo,
      'nome_arquivo': nomeArquivo,
      'criado_em': criadoEm.toIso8601String(),
    };
  }
}

/// origem de um item: veio do cálculo automático, foi adicionado à mão na
/// montagem, ou apareceu no espelho/recebimento sem ter sido pedido
/// (erro/extra do fornecedor).
enum OrigemItemPedidoCompra { sugestao, manual, conferencia }

OrigemItemPedidoCompra _origemFromString(String? valor) {
  switch (valor) {
    case 'sugestao':
      return OrigemItemPedidoCompra.sugestao;
    case 'conferencia':
      return OrigemItemPedidoCompra.conferencia;
    default:
      return OrigemItemPedidoCompra.manual;
  }
}

class ItemPedidoCompra {
  final String? id;
  final String produtoId;
  final String produtoNome;
  final String? produtoSubstitutoId;
  final String? produtoSubstitutoNome;
  final int? quantidadeSugerida;
  final int quantidadePedida;
  final int? quantidadeConfirmada;
  final int? quantidadeRecebida;
  final double custoUnitario;
  final double? custoConfirmado;
  final OrigemItemPedidoCompra origem;
  final String? observacao;

  ItemPedidoCompra({
    this.id,
    required this.produtoId,
    required this.produtoNome,
    this.produtoSubstitutoId,
    this.produtoSubstitutoNome,
    this.quantidadeSugerida,
    required this.quantidadePedida,
    this.quantidadeConfirmada,
    this.quantidadeRecebida,
    required this.custoUnitario,
    this.custoConfirmado,
    this.origem = OrigemItemPedidoCompra.manual,
    this.observacao,
  });

  double get subtotalPedido => quantidadePedida * custoUnitario;

  /// Verdadeiro quando o que o fornecedor confirmou/mandou não bate com o
  /// que foi pedido — pra mais, pra menos, ou produto trocado. Cobre
  /// qualquer tipo de erro do fornecedor, não só ruptura (quantidade a
  /// menos).
  bool get divergente {
    if (produtoSubstitutoId != null) return true;
    if (quantidadeConfirmada != null && quantidadeConfirmada != quantidadePedida) return true;
    return false;
  }

  ItemPedidoCompra copyWith({
    int? quantidadePedida,
    int? quantidadeConfirmada,
    bool quantidadeConfirmadaDefinir = false,
    int? quantidadeRecebida,
    double? custoConfirmado,
    String? produtoSubstitutoId,
    String? produtoSubstitutoNome,
    bool produtoSubstitutoDefinir = false,
    String? observacao,
  }) {
    return ItemPedidoCompra(
      id: id,
      produtoId: produtoId,
      produtoNome: produtoNome,
      produtoSubstitutoId: produtoSubstitutoDefinir ? produtoSubstitutoId : (produtoSubstitutoId ?? this.produtoSubstitutoId),
      produtoSubstitutoNome:
          produtoSubstitutoDefinir ? produtoSubstitutoNome : (produtoSubstitutoNome ?? this.produtoSubstitutoNome),
      quantidadeSugerida: quantidadeSugerida,
      quantidadePedida: quantidadePedida ?? this.quantidadePedida,
      quantidadeConfirmada: quantidadeConfirmadaDefinir ? quantidadeConfirmada : (quantidadeConfirmada ?? this.quantidadeConfirmada),
      quantidadeRecebida: quantidadeRecebida ?? this.quantidadeRecebida,
      custoUnitario: custoUnitario,
      custoConfirmado: custoConfirmado ?? this.custoConfirmado,
      origem: origem,
      observacao: observacao ?? this.observacao,
    );
  }

  factory ItemPedidoCompra.fromSupabase(Map<String, dynamic> row) {
    final produtoRow = row['produto'] as Map<String, dynamic>?;
    final substitutoRow = row['produto_substituto'] as Map<String, dynamic>?;
    return ItemPedidoCompra(
      id: row['id'] as String?,
      produtoId: row['produto_id'] as String,
      produtoNome: produtoRow?['nome']?.toString() ?? '',
      produtoSubstitutoId: row['produto_substituto_id'] as String?,
      produtoSubstitutoNome: substitutoRow?['nome']?.toString(),
      quantidadeSugerida: (row['quantidade_sugerida'] as num?)?.toInt(),
      quantidadePedida: (row['quantidade_pedida'] as num?)?.toInt() ?? 0,
      quantidadeConfirmada: (row['quantidade_confirmada'] as num?)?.toInt(),
      quantidadeRecebida: (row['quantidade_recebida'] as num?)?.toInt(),
      custoUnitario: (row['custo_unitario'] as num?)?.toDouble() ?? 0.0,
      custoConfirmado: (row['custo_confirmado'] as num?)?.toDouble(),
      origem: _origemFromString(row['origem']?.toString()),
      observacao: row['observacao']?.toString(),
    );
  }

  Map<String, dynamic> toSupabaseMap() {
    return {
      'produto_id': produtoId,
      'produto_substituto_id': produtoSubstitutoId,
      'quantidade_sugerida': quantidadeSugerida,
      'quantidade_pedida': quantidadePedida,
      'quantidade_confirmada': quantidadeConfirmada,
      'quantidade_recebida': quantidadeRecebida,
      'custo_unitario': custoUnitario,
      'custo_confirmado': custoConfirmado,
      'origem': origem.name,
      'observacao': observacao,
    };
  }
}

enum StatusPedidoCompra { rascunho, enviado, confirmado, recebido, cancelado }

StatusPedidoCompra statusPedidoCompraFromString(String valor) {
  return StatusPedidoCompra.values.firstWhere(
    (s) => s.name == valor,
    orElse: () => StatusPedidoCompra.rascunho,
  );
}

extension StatusPedidoCompraLabel on StatusPedidoCompra {
  String get label {
    switch (this) {
      case StatusPedidoCompra.rascunho:
        return 'Rascunho';
      case StatusPedidoCompra.enviado:
        return 'Enviado';
      case StatusPedidoCompra.confirmado:
        return 'Confirmado';
      case StatusPedidoCompra.recebido:
        return 'Recebido';
      case StatusPedidoCompra.cancelado:
        return 'Cancelado';
    }
  }
}

class PedidoCompra {
  final String? id;
  final Fornecedor fornecedor;
  final int? numeroSequencial;
  final StatusPedidoCompra status;
  final double valorTotal;
  final double? valorTotalConfirmado;
  final String? observacoes;
  final List<AnexoEspelho> anexosEspelho;
  final DateTime? dataEnvio;
  final DateTime? dataConfirmacao;
  final DateTime? dataPrevistaEntrega;
  final DateTime? dataRecebimento;
  final DateTime? createdAt;
  final List<ItemPedidoCompra> itens;

  PedidoCompra({
    this.id,
    required this.fornecedor,
    this.numeroSequencial,
    this.status = StatusPedidoCompra.rascunho,
    this.valorTotal = 0,
    this.valorTotalConfirmado,
    this.observacoes,
    this.anexosEspelho = const [],
    this.dataEnvio,
    this.dataConfirmacao,
    this.dataPrevistaEntrega,
    this.dataRecebimento,
    this.createdAt,
    this.itens = const [],
  });

  /// Verdadeiro quando o pedido tem pelo menos um item que não bate com o
  /// que foi confirmado/recebido — usado pra destacar o pedido na lista.
  bool get temDivergencia => itens.any((i) => i.divergente);

  factory PedidoCompra.fromSupabase(Map<String, dynamic> row) {
    final fornecedorRow = row['fornecedor'] as Map<String, dynamic>?;
    final itensRows = (row['itens_pedido_compra'] as List?) ?? [];
    final anexosRaw = (row['anexos_espelho'] as List?) ?? [];
    return PedidoCompra(
      id: row['id'] as String?,
      fornecedor: fornecedorRow != null ? Fornecedor.fromSupabase(fornecedorRow) : Fornecedor(nome: '—'),
      numeroSequencial: (row['numero_sequencial'] as num?)?.toInt(),
      status: statusPedidoCompraFromString(row['status']?.toString() ?? 'rascunho'),
      valorTotal: (row['valor_total'] as num?)?.toDouble() ?? 0.0,
      valorTotalConfirmado: (row['valor_total_confirmado'] as num?)?.toDouble(),
      observacoes: row['observacoes']?.toString(),
      anexosEspelho: anexosRaw.map((a) => AnexoEspelho.fromJson(a as Map<String, dynamic>)).toList(),
      dataEnvio: row['data_envio'] != null ? DateTime.parse(row['data_envio'].toString()) : null,
      dataConfirmacao: row['data_confirmacao'] != null ? DateTime.parse(row['data_confirmacao'].toString()) : null,
      dataPrevistaEntrega:
          row['data_prevista_entrega'] != null ? DateTime.parse(row['data_prevista_entrega'].toString()) : null,
      dataRecebimento: row['data_recebimento'] != null ? DateTime.parse(row['data_recebimento'].toString()) : null,
      createdAt: row['created_at'] != null ? DateTime.parse(row['created_at'].toString()) : null,
      itens: itensRows.map((i) => ItemPedidoCompra.fromSupabase(i as Map<String, dynamic>)).toList(),
    );
  }

  Map<String, dynamic> toSupabaseMap() {
    return {
      'fornecedor_id': fornecedor.id,
      'status': status.name,
      'observacoes': observacoes,
      'anexos_espelho': anexosEspelho.map((a) => a.toJson()).toList(),
      'data_envio': dataEnvio?.toIso8601String(),
      'data_confirmacao': dataConfirmacao?.toIso8601String(),
      'data_prevista_entrega': dataPrevistaEntrega?.toIso8601String(),
      'data_recebimento': dataRecebimento?.toIso8601String(),
    };
  }
}

/// Uma linha da RPC `sugestoes_pedido_compra` — ainda não é um pedido, só
/// a matéria-prima pra montar um (ver `PedidoCompraRepository.buscarSugestoes`).
class SugestaoCompra {
  final String produtoId;
  final String produtoNome;
  final String fornecedorId;
  final String fornecedorNome;
  final int? prazoEntregaDias;
  final int estoqueAtual;
  final double vendaMediaDiaria;
  final int quantidadeSugerida;
  final double custoUnitario;

  /// Classificação ABC (valor/importância) e XYZ (previsibilidade da
  /// demanda) — mesma fonte da Análise de Produtos (`matriz_abc_xyz`).
  /// Kraljic: só produto A/B traz linhas de outros fornecedores pra
  /// comparar (ver [[gestor_pedido_compra_fornecedor]]).
  final String classeAbc;
  final String classeXyz;

  /// true = esse é o fornecedor que seria usado de verdade pro pedido
  /// (principal, ou mais barato se ninguém for principal). false = essa
  /// linha é só pra comparação — o mesmo produto pode aparecer várias
  /// vezes, uma por fornecedor vinculado (só pra produto A/B).
  final bool fornecedorEscolhido;

  /// De onde veio [prazoEntregaDias]: 'real' (medido do pedido até a
  /// entrada da nota), 'cadastrado', 'nota' (estimado pela emissão -> entrada
  /// quando não há pedido no app) ou null (sem nenhuma informação).
  final String? prazoOrigem;

  /// Dias sem estoque na janela de análise — esses dias não entram na
  /// média de venda (zero venda por falta não é zero demanda).
  final int diasSemEstoque;

  /// Já pedido e ainda não recebido (pedido enviado/confirmado nos últimos
  /// 20 dias) — a quantidade sugerida já vem descontada disso.
  final int quantidadeACaminho;

  /// Estoque mínimo do cadastro e o que a sugestão usou de fato: o mínimo
  /// vira teto, limitado a ~60 dias de venda do produto (16/11).
  final int estoqueMinimoCadastrado;
  final int estoqueMinimoEfetivo;

  /// Produto com 90+ dias de cadastro que teve estoque em 30+ dos últimos
  /// 90 dias e vendeu ≤1 nesse período (ou, se ficou zerado quase o
  /// trimestre todo, vendeu ≤1 em 12 meses): a sugestão vem 0 (nem pelo
  /// mínimo) e o Lucas decide o que fazer.
  final bool emObservacao;
  final int vendas12Meses;
  final DateTime? ultimaVenda;
  final int vendas3Meses;
  final int diasComEstoque3Meses;

  /// Unidades vendidas na janela de análise (todos os canais; fracionado
  /// conta no produto fechado) e em quantos pedidos — pra conferir a
  /// sugestão contra o que de fato saiu (09/12).
  final double vendasPeriodo;
  final int pedidosPeriodo;

  SugestaoCompra({
    required this.produtoId,
    required this.produtoNome,
    required this.fornecedorId,
    required this.fornecedorNome,
    this.prazoEntregaDias,
    required this.estoqueAtual,
    required this.vendaMediaDiaria,
    required this.quantidadeSugerida,
    required this.custoUnitario,
    required this.classeAbc,
    required this.classeXyz,
    required this.fornecedorEscolhido,
    this.prazoOrigem,
    this.diasSemEstoque = 0,
    this.quantidadeACaminho = 0,
    this.estoqueMinimoCadastrado = 0,
    this.estoqueMinimoEfetivo = 0,
    this.emObservacao = false,
    this.vendas12Meses = 0,
    this.ultimaVenda,
    this.vendas3Meses = 0,
    this.diasComEstoque3Meses = 0,
    this.vendasPeriodo = 0,
    this.pedidosPeriodo = 0,
  });

  factory SugestaoCompra.fromSupabase(Map<String, dynamic> row) {
    return SugestaoCompra(
      produtoId: row['produto_id'] as String,
      produtoNome: row['produto_nome']?.toString() ?? '',
      fornecedorId: row['fornecedor_id'] as String,
      fornecedorNome: row['fornecedor_nome']?.toString() ?? '',
      prazoEntregaDias: (row['prazo_entrega_dias'] as num?)?.toInt(),
      estoqueAtual: (row['estoque_atual'] as num?)?.toInt() ?? 0,
      vendaMediaDiaria: (row['venda_media_diaria'] as num?)?.toDouble() ?? 0.0,
      quantidadeSugerida: (row['quantidade_sugerida'] as num?)?.toInt() ?? 0,
      custoUnitario: (row['custo_unitario'] as num?)?.toDouble() ?? 0.0,
      classeAbc: row['classe_abc']?.toString() ?? 'sem_dado',
      classeXyz: row['classe_xyz']?.toString() ?? 'sem_dado',
      fornecedorEscolhido: row['fornecedor_escolhido'] as bool? ?? true,
      prazoOrigem: row['prazo_origem'] as String?,
      diasSemEstoque: (row['dias_sem_estoque'] as num?)?.toInt() ?? 0,
      quantidadeACaminho: (row['quantidade_a_caminho'] as num?)?.toInt() ?? 0,
      estoqueMinimoCadastrado: (row['estoque_minimo_cadastrado'] as num?)?.toInt() ?? 0,
      estoqueMinimoEfetivo: (row['estoque_minimo_efetivo'] as num?)?.toInt() ?? 0,
      emObservacao: row['em_observacao'] as bool? ?? false,
      vendas12Meses: (row['vendas_12_meses'] as num?)?.toInt() ?? 0,
      ultimaVenda: row['ultima_venda'] == null ? null : DateTime.tryParse(row['ultima_venda'].toString()),
      vendas3Meses: (row['vendas_3_meses'] as num?)?.toInt() ?? 0,
      diasComEstoque3Meses: (row['dias_com_estoque_3_meses'] as num?)?.toInt() ?? 0,
      vendasPeriodo: (row['vendas_periodo'] as num?)?.toDouble() ?? 0,
      pedidosPeriodo: (row['pedidos_periodo'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Desempenho real de um fornecedor (`desempenho_fornecedores`) — a partir
/// dos pedidos de compra já recebidos: prazo de entrega REAL (não o
/// cadastrado), confiabilidade (entregou no prazo prometido?) e volume
/// total comprado (pra saber quando vale renegociar por quantidade). Ver
/// [[gestor_pedido_compra_fornecedor]].
class DesempenhoFornecedor {
  final String fornecedorId;
  final int pedidosRecebidos;
  final double? prazoMedioRealDias;

  /// Positivo = atrasou em média N dias; negativo = entregou adiantado.
  /// Null = nenhum pedido recebido tinha data prevista pra comparar (ex:
  /// pedidos antigos, de antes do sistema calcular isso automaticamente).
  final double? atrasoMedioDias;
  final double? pctNoPrazo;
  final double valorTotalComprado;

  DesempenhoFornecedor({
    required this.fornecedorId,
    required this.pedidosRecebidos,
    this.prazoMedioRealDias,
    this.atrasoMedioDias,
    this.pctNoPrazo,
    required this.valorTotalComprado,
  });

  factory DesempenhoFornecedor.fromSupabase(Map<String, dynamic> row) {
    return DesempenhoFornecedor(
      fornecedorId: row['fornecedor_id'] as String,
      pedidosRecebidos: (row['pedidos_recebidos'] as num?)?.toInt() ?? 0,
      prazoMedioRealDias: (row['prazo_medio_real_dias'] as num?)?.toDouble(),
      atrasoMedioDias: (row['atraso_medio_dias'] as num?)?.toDouble(),
      pctNoPrazo: (row['pct_no_prazo'] as num?)?.toDouble(),
      valorTotalComprado: (row['valor_total_comprado'] as num?)?.toDouble() ?? 0.0,
    );
  }
}
