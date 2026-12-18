class CampanhaAtivacao {
  final String id;
  final String nome;
  final String? descricao;
  final DateTime criadoEm;
  final DateTime? arquivadaEm;

  /// Corpo da mensagem salvo pelo usuário como padrão dessa campanha (sem a
  /// saudação "Oi, Nome!" — essa parte continua gerada por contato). Null
  /// quando ninguém salvou nada ainda, e a tela cai de volta pra sugestão
  /// padrão por perfil (vip/inativo/genérico) que já existia antes.
  final String? mensagemPadrao;

  /// Quem gerou essa campanha automaticamente (`carrinho_abandonado`,
  /// `prontos_recompra`, etc) — null pra campanha criada manualmente pelo
  /// usuário. Usado pra escolher a sugestão de mensagem certa por tipo.
  final String? origemSistema;

  /// Envio automático pelo WhatsApp oficial (modelo aprovado na Meta). O
  /// envio manual continua funcionando com ele ligado ou desligado.
  final bool envioAutomatico;

  /// Nome do modelo aprovado na Meta — sem ele o automático não pode ligar
  /// (constraint no banco).
  final String? modeloWhatsapp;
  final int envioAtrasoMinutos;

  /// Envio pelo WhatsApp oficial, configurável por campanha (05/12):
  /// cabeçalho de imagem do modelo (`{nome}` vira o primeiro nome do
  /// cliente), variáveis do corpo em ordem ({{1}}, {{2}}...: `nome`,
  /// `produto_ultimo_pedido`, `loja`) e o texto gravado na conversa depois
  /// do envio (aceita {nome}, {produto}, {loja}).
  final String? modeloImagemUrl;
  final List<String> modeloVariaveis;
  final String? modeloTexto;

  /// Imagem do envio MANUAL (17/12): ao tocar em enviar, o Gestor no Windows
  /// copia a imagem pro Ctrl+V e abre o WhatsApp com o texto.
  final String? imagemManualUrl;

  bool get arquivada => arquivadaEm != null;

  CampanhaAtivacao({
    required this.id,
    required this.nome,
    this.descricao,
    required this.criadoEm,
    this.arquivadaEm,
    this.mensagemPadrao,
    this.origemSistema,
    this.envioAutomatico = false,
    this.modeloWhatsapp,
    this.envioAtrasoMinutos = 60,
    this.modeloImagemUrl,
    this.modeloVariaveis = const ['nome'],
    this.modeloTexto,
    this.imagemManualUrl,
  });

  factory CampanhaAtivacao.fromSupabase(Map<String, dynamic> row) {
    return CampanhaAtivacao(
      id: row['id'] as String,
      nome: row['nome'] as String,
      descricao: row['descricao'] as String?,
      criadoEm: DateTime.parse(row['criado_em'] as String),
      arquivadaEm: row['deleted_at'] != null ? DateTime.parse(row['deleted_at'] as String) : null,
      mensagemPadrao: row['mensagem_padrao'] as String?,
      origemSistema: row['origem_sistema'] as String?,
      envioAutomatico: row['envio_automatico'] as bool? ?? false,
      modeloWhatsapp: row['modelo_whatsapp'] as String?,
      envioAtrasoMinutos: (row['envio_atraso_minutos'] as num?)?.toInt() ?? 60,
      modeloImagemUrl: row['modelo_imagem_url'] as String?,
      modeloVariaveis: (row['modelo_variaveis'] as List?)?.map((e) => e.toString()).toList() ?? const ['nome'],
      modeloTexto: row['modelo_texto'] as String?,
      imagemManualUrl: row['imagem_manual_url'] as String?,
    );
  }
}

/// Métricas da campanha (RPC `obter_metricas_campanha`). Desde 17/11 só conta
/// quem RECEBEU a mensagem e só pedidos não cancelados até 14 dias depois do
/// envio — antes somava tudo desde a entrada na lista, mesmo sem envio.
class MetricasCampanha {
  final int totalContatos;
  final int enviados;
  final int ativados;
  final int comPedido;
  final int recompraram;
  final double valorTotal;
  final double ticketMedio;
  final int carrinhoAbandonado;
  final int favoritosSemCompra;
  final int pedidosSite;
  final int pedidosWhatsapp;

  /// Grupo de controle (só "Prontos pra recompra"): sorteados pra não
  /// receber mensagem. A comparação usa só quem já tem 14 dias na lista
  /// (`*Maduros`), contando a partir da entrada na lista nos dois grupos.
  final int controleContatos;
  final int controleComPedido;
  final int controleMaduros;
  final int enviadosDesdeEntradaComPedido;
  final int enviadosMaduros;

  MetricasCampanha({
    required this.totalContatos,
    this.enviados = 0,
    required this.ativados,
    required this.comPedido,
    required this.recompraram,
    required this.valorTotal,
    required this.ticketMedio,
    required this.carrinhoAbandonado,
    required this.favoritosSemCompra,
    required this.pedidosSite,
    required this.pedidosWhatsapp,
    this.controleContatos = 0,
    this.controleComPedido = 0,
    this.controleMaduros = 0,
    this.enviadosDesdeEntradaComPedido = 0,
    this.enviadosMaduros = 0,
  });

  factory MetricasCampanha.fromSupabase(Map<String, dynamic> row) {
    int i(String k) => (row[k] as num?)?.toInt() ?? 0;
    return MetricasCampanha(
      totalContatos: i('total_contatos'),
      enviados: i('enviados'),
      controleContatos: i('controle_contatos'),
      controleComPedido: i('controle_com_pedido'),
      controleMaduros: i('controle_maduros'),
      enviadosDesdeEntradaComPedido: i('enviados_desde_entrada_com_pedido'),
      enviadosMaduros: i('enviados_maduros'),
      ativados: (row['ativados'] as num?)?.toInt() ?? 0,
      comPedido: (row['com_pedido'] as num?)?.toInt() ?? 0,
      recompraram: (row['recompraram'] as num?)?.toInt() ?? 0,
      valorTotal: (row['valor_total'] as num?)?.toDouble() ?? 0,
      ticketMedio: (row['ticket_medio'] as num?)?.toDouble() ?? 0,
      carrinhoAbandonado: (row['carrinho_abandonado'] as num?)?.toInt() ?? 0,
      favoritosSemCompra: (row['favoritos_sem_compra'] as num?)?.toInt() ?? 0,
      pedidosSite: (row['pedidos_site'] as num?)?.toInt() ?? 0,
      pedidosWhatsapp: (row['pedidos_whatsapp'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Uma linha de retorno de `filtrar_clientes_campanha` — cliente que bate
/// com os critérios escolhidos na tela de filtros reutilizável, ainda não
/// confirmado como contato da campanha (isso só acontece ao chamar
/// `adicionarContatosFiltrados`).
class ClienteFiltradoCampanha {
  final String clienteId;
  final String nome;
  final String telefoneEfetivo;
  final String? canalOrigem;
  final String? segmento;
  final int diasInatividade;
  final int qtdPedidos;
  final double valorTotal;
  final double ticketMedio;

  /// Posição relativa dentro do resultado já filtrado/ordenado (maior =
  /// mais prioritário) — calculada no banco a partir do critério de
  /// ordenação escolhido (`ordenar_por`/`ordem`), não recalculada aqui.
  final int prioridadeOrdenacao;

  ClienteFiltradoCampanha({
    required this.clienteId,
    required this.nome,
    required this.telefoneEfetivo,
    this.canalOrigem,
    this.segmento,
    required this.diasInatividade,
    required this.qtdPedidos,
    required this.valorTotal,
    required this.ticketMedio,
    required this.prioridadeOrdenacao,
  });

  factory ClienteFiltradoCampanha.fromSupabase(Map<String, dynamic> row) {
    return ClienteFiltradoCampanha(
      clienteId: row['cliente_id'] as String,
      nome: row['nome'] as String,
      telefoneEfetivo: row['telefone_efetivo'] as String,
      canalOrigem: row['canal_origem'] as String?,
      segmento: row['segmento'] as String?,
      diasInatividade: (row['dias_inatividade'] as num?)?.toInt() ?? 0,
      qtdPedidos: (row['qtd_pedidos'] as num?)?.toInt() ?? 0,
      valorTotal: (row['valor_total'] as num?)?.toDouble() ?? 0,
      ticketMedio: (row['ticket_medio'] as num?)?.toDouble() ?? 0,
      prioridadeOrdenacao: (row['prioridade_ordenacao'] as num?)?.toInt() ?? 0,
    );
  }
}

class ContatoCampanha {
  final String contatoId;
  final String telefone;
  final String? nomeWhatsapp;
  final String? origem;
  final DateTime? enviadoEm;
  final double? valorReferencia;
  final String? perfil;
  final String? mensagemPersonalizada;

  /// Produtos vencidos desse contato (campanha "Prontos pra recompra") — só
  /// os nomes, pra montar a mensagem. Os dias/ciclo de cada um ficam em
  /// [mensagemPersonalizada] (referência interna, não vai na mensagem).
  final List<String> produtosPendentes;

  /// Código + nome curto de cada produto de [produtosPendentes], na mesma
  /// ordem — pra mensagem de recompra levar o link do produto no site.
  final List<ProdutoLinkCampanha> produtosLinks;

  /// Estoque do produto citado na mensagem, nas campanhas que citam o último
  /// pedido (Natal). Null = campanha não cita produto, não mostra indicador.
  final double? estoqueUltimoProduto;
  final String? clienteId;
  final String? nomeCliente;
  final bool ativou;
  final int qtdPedidos;
  final double valorGasto;
  final bool temCarrinhoAbandonado;
  final bool temFavoritoSemCompra;

  bool get enviado => enviadoEm != null;

  ContatoCampanha({
    required this.contatoId,
    required this.telefone,
    this.nomeWhatsapp,
    this.origem,
    this.enviadoEm,
    this.valorReferencia,
    this.perfil,
    this.mensagemPersonalizada,
    this.produtosPendentes = const [],
    this.produtosLinks = const [],
    this.estoqueUltimoProduto,
    this.clienteId,
    this.nomeCliente,
    required this.ativou,
    required this.qtdPedidos,
    required this.valorGasto,
    this.temCarrinhoAbandonado = false,
    this.temFavoritoSemCompra = false,
  });

  ContatoCampanha copyWith({DateTime? enviadoEm, bool limparEnviadoEm = false}) {
    return ContatoCampanha(
      contatoId: contatoId,
      telefone: telefone,
      nomeWhatsapp: nomeWhatsapp,
      origem: origem,
      enviadoEm: limparEnviadoEm ? null : (enviadoEm ?? this.enviadoEm),
      valorReferencia: valorReferencia,
      perfil: perfil,
      mensagemPersonalizada: mensagemPersonalizada,
      produtosPendentes: produtosPendentes,
      produtosLinks: produtosLinks,
      estoqueUltimoProduto: estoqueUltimoProduto,
      clienteId: clienteId,
      nomeCliente: nomeCliente,
      ativou: ativou,
      qtdPedidos: qtdPedidos,
      valorGasto: valorGasto,
      temCarrinhoAbandonado: temCarrinhoAbandonado,
      temFavoritoSemCompra: temFavoritoSemCompra,
    );
  }

  factory ContatoCampanha.fromSupabase(Map<String, dynamic> row) {
    return ContatoCampanha(
      contatoId: row['contato_id'] as String,
      telefone: row['telefone'] as String,
      nomeWhatsapp: row['nome_whatsapp'] as String?,
      origem: row['origem'] as String?,
      enviadoEm: row['enviado_em'] != null ? DateTime.parse(row['enviado_em'] as String) : null,
      valorReferencia: (row['valor_referencia'] as num?)?.toDouble(),
      perfil: row['perfil'] as String?,
      mensagemPersonalizada: row['mensagem_personalizada'] as String?,
      produtosPendentes: (row['produtos_pendentes'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const [],
      produtosLinks: (row['produtos_links'] as List<dynamic>?)
              ?.map((e) => ProdutoLinkCampanha.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      estoqueUltimoProduto: (row['estoque_ultimo_produto'] as num?)?.toDouble(),
      clienteId: row['cliente_id'] as String?,
      nomeCliente: row['nome_cliente'] as String?,
      ativou: row['ativou'] as bool? ?? false,
      qtdPedidos: (row['qtd_pedidos'] as num?)?.toInt() ?? 0,
      valorGasto: (row['valor_gasto'] as num?)?.toDouble() ?? 0,
      temCarrinhoAbandonado: row['tem_carrinho_abandonado'] as bool? ?? false,
      temFavoritoSemCompra: row['tem_favorito_sem_compra'] as bool? ?? false,
    );
  }
}

class ProdutoLinkCampanha {
  final String id;
  final String rotulo;

  const ProdutoLinkCampanha({required this.id, required this.rotulo});

  factory ProdutoLinkCampanha.fromJson(Map<String, dynamic> json) =>
      ProdutoLinkCampanha(id: json['id'] as String, rotulo: json['rotulo'] as String);
}

/// Informação extra do contato pro card da campanha (função
/// `campanha_contatos_detalhes`, buscada à parte da lista — se falhar, o card
/// continua só com o básico). Compras é o histórico todo do cliente (todos os
/// cadastros dele com o mesmo celular), não só desde que entrou na campanha.
class DetalhesContatoCampanha {
  final int pedidos;
  final double? totalGasto;
  final DateTime? primeiroPedidoEm;
  final DateTime? ultimoPedidoEm;
  final String? ultimoCanal;
  final double? ultimoValor;
  final String? ultimoItens;

  /// Pets cadastrados ("Thor (Cão, Golden)").
  final String? pets;

  /// Sem pet cadastrado: espécie dos produtos que ele compra (cão, gato, cão e gato).
  final String? compraPara;
  final DateTime? ultimaMsgEm;

  /// 'cliente' ou 'loja'.
  final String? ultimaMsgDe;
  final String? ultimaMsgTexto;
  final List<CampanhaRecebida> outrasCampanhas;

  const DetalhesContatoCampanha({
    this.pedidos = 0,
    this.totalGasto,
    this.primeiroPedidoEm,
    this.ultimoPedidoEm,
    this.ultimoCanal,
    this.ultimoValor,
    this.ultimoItens,
    this.pets,
    this.compraPara,
    this.ultimaMsgEm,
    this.ultimaMsgDe,
    this.ultimaMsgTexto,
    this.outrasCampanhas = const [],
  });

  static DateTime? _data(dynamic v) => v == null ? null : DateTime.tryParse(v as String)?.toLocal();

  factory DetalhesContatoCampanha.fromJson(Map<String, dynamic> j) => DetalhesContatoCampanha(
        pedidos: (j['pedidos'] as num?)?.toInt() ?? 0,
        totalGasto: (j['total_gasto'] as num?)?.toDouble(),
        primeiroPedidoEm: _data(j['primeiro_pedido_em']),
        ultimoPedidoEm: _data(j['ultimo_pedido_em']),
        ultimoCanal: j['ultimo_canal'] as String?,
        ultimoValor: (j['ultimo_valor'] as num?)?.toDouble(),
        ultimoItens: j['ultimo_itens'] as String?,
        pets: j['pets'] as String?,
        compraPara: j['compra_para'] as String?,
        ultimaMsgEm: _data(j['ultima_msg_em']),
        ultimaMsgDe: j['ultima_msg_de'] as String?,
        ultimaMsgTexto: j['ultima_msg_texto'] as String?,
        outrasCampanhas: (j['outras_campanhas'] as List<dynamic>?)
                ?.map((e) => CampanhaRecebida.fromJson(e as Map<String, dynamic>))
                .toList() ??
            const [],
      );
}

class CampanhaRecebida {
  final String nome;
  final DateTime enviadoEm;

  /// Mandou mensagem pra loja em até 3 dias depois do envio.
  final bool respondeu;

  const CampanhaRecebida({required this.nome, required this.enviadoEm, required this.respondeu});

  factory CampanhaRecebida.fromJson(Map<String, dynamic> j) => CampanhaRecebida(
        nome: j['nome'] as String? ?? '',
        enviadoEm: DateTime.parse(j['enviado_em'] as String).toLocal(),
        respondeu: j['respondeu'] as bool? ?? false,
      );
}
