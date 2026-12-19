import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../config/mercado_pago_config.dart';
import '../config/supabase_config.dart';
import '../models/cliente.dart';
import '../models/produto.dart';
import '../models/venda.dart';

/// Uma entrada da linha do tempo de status de um pedido (ver
/// `VendaRepository.historicoStatus`).
typedef EventoStatusPedido = ({String status, DateTime dataHora});

/// Camada de acesso a dados de vendas. Cada "Venda" do app vira um registro
/// em `pedidos` (+ `itens_pedido`) no Supabase — a mesma tabela usada pelos
/// pedidos vindos de WhatsApp/iFood/site, só que com origem = 'loja_fisica'.
class VendaRepository {
  // produtos!itens_pedido_produto_id_fkey (não só "produtos(*)") porque
  // itens_pedido ganhou uma 2ª FK pra produtos (grupo_kit_id, feature de
  // Kits) — sem desambiguar, o PostgREST não sabe por qual FK embutir e
  // toda consulta de vendas quebra com PGRST201 "more than one
  // relationship was found". A chave no JSON de resposta continua
  // "produtos" (o "!fkey" só escolhe o caminho, não vira alias).
  static const _selectComItensECliente =
      '*, cliente:clientes(*, recebe_push), itens_pedido(*, produtos!itens_pedido_produto_id_fkey(*)), '
      'cupons_uso(cupom_id, cupons(codigo, tipo_desconto, valor)), '
      'marketplace_pedidos(id, rastreio_latitude, rastreio_longitude, rastreio_eta_entrega, rastreio_atualizado_em, '
      'separacao_status, separacao_erro, numero_exibicao, pedidos_cliente_na_plataforma, telefone_localizador, telefone_localizador_expira_em, '
      'codigo_retirada_exibicao, link_confirmacao_entrega, agendado, entrega_prevista_inicio, entrega_prevista_fim, '
      'taxa_servico_cliente, campanha_marketplace, cupom_marketplace, politica_substituicao, entregador_tipo, '
      'taxa_comissao, taxa_gateway, incentivo_promocional_ifood, taxa_entrega_marketplace, '
      'taxa_entrega_paga, incentivo_promocional_loja, incentivo_promocional_external, incentivo_promocional_chain)';
  // previsao_entrega_inicio/fim já vêm no '*' de pedidos (coluna própria,
  // não de marketplace_pedidos) — sem precisar listar explicitamente.

  /// Pedidos criados a partir de [desde] (null = todos) MAIS qualquer pedido
  /// ainda em andamento ou aguardando pagamento, de qualquer data — a Fila
  /// de Pedidos nunca pode perder um pedido aberto só porque é antigo.
  ///
  /// Paginado explicitamente: o Supabase corta em 1000 linhas por consulta
  /// (achado real 30/09 — com 4.500+ pedidos, só os 1000 mais recentes
  /// chegavam, desde 28/06, e toda tela de período antigo ficava truncada
  /// em silêncio).
  Future<List<Venda>> listar({DateTime? desde}) async {
    const tamanhoPagina = 1000;
    final abertos = [...StatusPedido.emAndamento, StatusPedido.aguardandoPagamento].join(',');
    final linhas = <Map<String, dynamic>>[];
    var pagina = 0;
    while (true) {
      final inicio = pagina * tamanhoPagina;
      var consulta = supabase.from('pedidos').select(_selectComItensECliente).isFilter('deleted_at', null);
      if (desde != null) {
        consulta = consulta.or('created_at.gte.${desde.toUtc().toIso8601String()},status.in.($abertos)');
      }
      final resultado = await consulta
          .order('created_at', ascending: false)
          // Desempate estável entre páginas (pedidos reconciliados do iFood
          // compartilham o mesmo created_at do dia).
          .order('id', ascending: true)
          .range(inicio, inicio + tamanhoPagina - 1);
      linhas.addAll(List<Map<String, dynamic>>.from(resultado));
      if (resultado.length < tamanhoPagina) break;
      pagina++;
    }

    return linhas.map(_vendaFromRow).toList();
  }

  /// Histórico de compras de um cliente específico (usado na aba "Compras"
  /// da tela de detalhes do cliente).
  /// Pedidos do cliente E de qualquer outro cadastro (outro canal) já
  /// vinculado a ele como a mesma pessoa (ver `listar_grupo_pessoa`,
  /// plano "Identidade de Cliente Cross-Canal") — sem vínculo nenhum,
  /// `listar_grupo_pessoa` devolve só o próprio id, comportamento
  /// idêntico ao de antes.
  Future<List<Venda>> listarPorCliente(String clienteId) async {
    final grupo = await supabase.rpc('listar_grupo_pessoa', params: {'p_cliente_id': clienteId});
    final ids = (grupo as List).map((r) => r['id'] as String).toList();

    final data = await supabase
        .from('pedidos')
        .select(_selectComItensECliente)
        .inFilter('cliente_id', ids)
        .isFilter('deleted_at', null)
        .order('created_at', ascending: false);

    return (data as List)
        .map((row) => _vendaFromRow(row as Map<String, dynamic>))
        .toList();
  }

  Future<Venda> registrar(Venda venda, {required String empresaId}) async {
    final lucroTotal = venda.itens.fold<double>(0, (soma, i) => soma + i.lucroTotal);
    final margemPercentual = venda.valorTotal > 0 ? (lucroTotal / venda.valorTotal * 100) : 0.0;

    // Só a venda de BALCÃO já sai como entregue: o cliente está na loja e
    // leva o produto na hora. Retirada (cliente vem buscar depois, ex: pediu
    // pelo WhatsApp) e entrega passam pela Fila de Pedidos — até 17/11 toda
    // retirada "quero agora" nascia entregue e sumia da Fila (pedido 11225).
    // Mesmo o balcão nasce pendente e avança logo depois do insert: lucro
    // real e intervalo de recompra só são calculados por trigger de UPDATE
    // do status.
    final vendaDeBalcao = venda.balcao && !venda.temEntrega && !venda.agendadoManualmente;

    // Preencher a forma de pagamento na tela não significa que o dinheiro
    // já entrou — só no balcão ele é cobrado na hora. Retirada e entrega
    // ficam pendentes e são confirmadas pelo banco quando o pedido é marcado
    // como entregue (trigger `confirmar_pagamento_entrega_loja_fisica`).
    final statusPagamentoInicial = vendaDeBalcao ? 'pago' : 'pendente';
    final modalidade = vendaDeBalcao ? 'balcao' : (venda.temEntrega ? 'entrega' : 'retirada');

    final itensPayload = venda.itens.map((item) {
      final margemItem = item.precoUnitario > 0
          ? ((item.precoUnitario - item.custoUnitario) / item.precoUnitario * 100)
          : 0.0;
      return {
        'produto_id': item.produto.id,
        'quantidade': item.quantidade,
        'preco_unitario': item.precoUnitario,
        'custo_unitario': item.custoUnitario,
        'subtotal': item.precoTotal,
        'margem_item': margemItem,
        'grupo_kit_id': item.grupoKitId,
      };
    }).toList();

    // pedido + itens numa transação só (função `registrar_pedido_completo`)
    // — antes eram dois inserts separados, e se o dos itens falhasse (ex:
    // trigger de estoque negativo, carrinho com item que ficou sem estoque
    // entre a seleção e o fechamento da venda), o pedido já criado ficava
    // órfão pra sempre na Fila de Pedidos com 0 itens.
    final pedidoInserido = await supabase.rpc('registrar_pedido_completo', params: {
      'p_pedido': {
        'empresa_id': empresaId,
        'cliente_id': venda.cliente.idCliente,
        'vendedor_id': supabase.auth.currentUser?.id,
        'status': StatusPedido.pendente,
        'origem': 'app',
        'origem_tipo': 'proprio',
        'canal_venda': 'loja_fisica',
        'tipo_pagamento': venda.metodoPagamento,
        'status_pagamento': statusPagamentoInicial,
        'valor_produtos': venda.subtotal,
        'valor_entrega': venda.valorEntrega,
        'desconto': venda.desconto,
        // Cupom: o app já validou via CarrinhoProvider.aplicarCupom antes
        // de chegar aqui (mesmo momento em que já confia no desconto
        // manual digitado pelo atendente) — registrar_pedido_completo só
        // loga o uso atomicamente com a criação do pedido.
        'cupom_id': venda.cupomId,
        'valor_desconto_cupom': venda.cupomId != null ? venda.desconto : null,
        'valor_total': venda.valorTotal,
        'custo_total': venda.custoTotal,
        'lucro_bruto': lucroTotal,
        'margem_percentual': margemPercentual,
        // .toUtc() explícito: previsaoEntregaInicio/Fim vêm de DateTime.now()
        // (hora local do celular) + Duration — sem converter pra UTC antes de
        // serializar, o Postgres (coluna timestamptz) trata os dígitos locais
        // como se já fossem UTC, adiantando a previsão pelo fuso do
        // dispositivo inteiro (ex: 3h em SP) e fazendo o pedido nascer já
        // "atrasado" na Fila de Pedidos.
        'previsao_entrega_inicio': venda.previsaoEntregaInicio?.toUtc().toIso8601String(),
        'previsao_entrega_fim': venda.previsaoEntregaFim?.toUtc().toIso8601String(),
        'observacoes': venda.observacao,
        'metadata': {
          'valorPago': venda.valorPago,
          'troco': venda.troco,
          'saldoUsado': venda.saldoUsado,
          'entregaSelecionada': venda.entregaSelecionada,
          'modalidade': modalidade,
          'pagamentosDetalhados': venda.pagamentosDetalhados,
          if (venda.agendadoManualmente) 'agendado': true,
          if (venda.parcelasCartao != null && venda.parcelasCartao! > 1) 'parcelas': venda.parcelasCartao,
          if (venda.jurosParcelamento != null && venda.jurosParcelamento! > 0)
            'jurosParcelamento': venda.jurosParcelamento,
        },
      },
      'p_itens': itensPayload,
    }) as Map<String, dynamic>;

    final pedidoId = pedidoInserido['id'] as String;

    // A venda já está gravada: se o avanço falhar, ela só fica na Fila pra
    // concluir à mão, sem perder nada.
    var statusFinal = pedidoInserido['status']?.toString() ?? StatusPedido.pendente;
    if (vendaDeBalcao) {
      try {
        await avancarStatus(pedidoId, StatusPedido.entregue);
        statusFinal = StatusPedido.entregue;
      } catch (e) {
        debugPrint('Venda de balcão $pedidoId ficou pendente: $e');
      }
    }

    // copyWith (não `Venda(...)` na mão) — um construtor manual esquece
    // silenciosamente qualquer campo que não seja resposta do servidor (já
    // aconteceu: parcelasCartao/jurosParcelamento ficavam null no recibo
    // aberto na hora, mesmo salvos certo no banco, porque não estavam
    // listados aqui).
    return venda.copyWith(
      idVenda: pedidoId,
      numeroSequencial: (pedidoInserido['numero_sequencial'] as num?)?.toInt(),
      dataVenda: DateTime.tryParse(pedidoInserido['created_at'].toString())?.toLocal() ?? DateTime.now(),
      lucroTotal: lucroTotal,
      status: statusFinal,
      statusPagamento: statusPagamentoInicial,
      balcao: vendaDeBalcao,
      canalVenda: pedidoInserido['canal_venda']?.toString() ?? 'loja_fisica',
      vendedorId: pedidoInserido['vendedor_id'] as String?,
    );
  }

  /// Avança o pedido pro próximo status do ciclo de vida (ver
  /// `Venda.proximoStatus`) — usado pela Fila de Pedidos.
  Future<void> avancarStatus(String idVenda, String novoStatus) async {
    await supabase.from('pedidos').update({'status': novoStatus}).eq('id', idVenda);
  }

  /// Agenda (ou muda o horário de) um pedido já criado — cliente pediu pra
  /// receber/retirar mais tarde. Regras no banco (`reagendar_pedido`): só
  /// pedido em andamento e de canal próprio.
  Future<void> reagendar(String idVenda, DateTime inicio, DateTime fim) async {
    await supabase.rpc('reagendar_pedido', params: {
      'p_pedido_id': idVenda,
      'p_inicio': inicio.toUtc().toIso8601String(),
      'p_fim': fim.toUtc().toIso8601String(),
    });
  }

  /// Tira o agendamento (volta a "quero agora"): o banco recalcula a
  /// previsão a partir de agora (`desagendar_pedido` — faixa da zona na
  /// entrega, prazo de retirada da loja na retirada).
  Future<void> desagendar(String idVenda) async {
    await supabase.rpc('desagendar_pedido', params: {'p_pedido_id': idVenda});
  }

  /// Troca pra entrega na zona [zonaId] ou pra retirada (null). Frete,
  /// total (juros de parcelamento inclusos) e previsão recalculados no
  /// banco (`alterar_entrega_pedido`); histórico em metadata.alteracoesEntrega.
  Future<void> alterarEntrega(String idVenda, String? zonaId) async {
    await supabase.rpc('alterar_entrega_pedido', params: {'p_pedido_id': idVenda, 'p_zona_id': zonaId});
  }

  /// Marca como pago antes da entrega (ex: Pix antecipado) ou desfaz —
  /// `marcar_pagamento_pedido`.
  Future<void> marcarPagamento(String idVenda, bool pago) async {
    await supabase.rpc('marcar_pagamento_pedido', params: {'p_pedido_id': idVenda, 'p_pago': pago});
  }

  /// Volta o status marcado por engano (`voltar_status_pedido`): sem
  /// mensagem pro cliente; de entregue só o dono, e o pagamento confirmado
  /// na entrega volta a ficar a cobrar. Registro em metadata.statusCorrigido.
  Future<void> voltarStatus(String idVenda, String status) async {
    await supabase.rpc('voltar_status_pedido', params: {'p_pedido_id': idVenda, 'p_status': status});
  }

  /// Troca a forma de pagamento (e parcelas, se for cartão de crédito) de
  /// uma venda de balcão já registrada — caso real: cliente falou "débito"
  /// na hora de montar o pedido mas na entrega paga com Pix, ou pede pra
  /// parcelar um crédito que tinha sido combinado à vista. Tudo recalculado
  /// no banco (`alterar_forma_pagamento_pedido`, juros incluso), nunca
  /// confia em valor vindo do app. Pedido já 'entregue'/'concluido' só
  /// aceita se quem chama for o dono da empresa — a função rejeita sozinha
  /// nesse caso.
  Future<Venda> alterarFormaPagamento(
    String idVenda,
    String tipoPagamento, {
    int? parcelas,
    double? valorPago,
    double? troco,
  }) async {
    final row = await supabase.rpc('alterar_forma_pagamento_pedido', params: {
      'p_pedido_id': idVenda,
      'p_tipo_pagamento': tipoPagamento,
      'p_parcelas': parcelas,
      'p_valor_pago': valorPago,
      'p_troco': troco,
    }) as Map<String, dynamic>;

    return _vendaFromRow(await _buscarComItensECliente(row['id'] as String));
  }

  Future<Map<String, dynamic>> _buscarComItensECliente(String idVenda) async {
    return await supabase.from('pedidos').select(_selectComItensECliente).eq('id', idVenda).single();
  }

  /// Edita os itens de um pedido em andamento — tudo em
  /// `editar_itens_pedido` no banco (atômico): acerta estoque, recalcula o
  /// total pela diferença dos produtos (desconto/frete/PetCash/cupom ficam
  /// como estavam) e guarda o antes/depois em metadata.edicoes.
  /// [itens]: `{'id': itens_pedido.id, 'quantidade': n}` pra item que já
  /// existia (0 = tirar) e `{'produto_id': id, 'quantidade': n}` pra produto
  /// novo, com preço e custo vindos do cadastro.
  Future<Venda> editarItens(String idVenda, List<Map<String, dynamic>> itens, {String? motivo}) async {
    await supabase.rpc('editar_itens_pedido', params: {
      'p_pedido_id': idVenda,
      'p_itens': itens,
      'p_motivo': motivo,
    });
    return buscarPorId(idVenda);
  }

  /// Devolve no Mercado Pago só a diferença de um pedido pago online que
  /// foi editado pra menos (metadata.estornoParcialPendente) — mesmo
  /// endpoint do estorno total, com `valor`; o site confere o valor contra
  /// o pendente gravado pelo banco.
  Future<void> estornarDiferenca(String idVenda, double valor) async {
    final sessao = supabase.auth.currentSession;
    if (sessao == null) throw Exception('Sessão expirada — entre de novo.');

    final resposta = await http.post(
      Uri.parse('$kSiteBaseUrl/api/mercadopago/estornar'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${sessao.accessToken}'},
      body: jsonEncode({'pedidoId': idVenda, 'valor': valor}),
    );

    if (resposta.statusCode != 200) {
      final corpo = jsonDecode(resposta.body) as Map<String, dynamic>;
      throw Exception(corpo['erro']?.toString() ?? 'Não foi possível estornar a diferença.');
    }
  }

  /// Cancela uma venda já registrada: devolve estoque, devolve saldo do
  /// cliente usado como pagamento e recalcula as métricas do cliente —
  /// tudo dentro da função `cancelar_pedido` no banco (atômico). Pedidos
  /// com status 'entregue'/'concluido' são bloqueados por trigger contra
  /// qualquer outra edição, só a transição para 'cancelado' é permitida.
  /// `avisarCliente: false` usa `cancelar_pedido_sem_aviso`: mesmo
  /// cancelamento, só sem a mensagem de status pro cliente (pedido velho,
  /// teste, duplicado).
  Future<void> cancelar(String idVenda,
      {String? motivoCodigo, String? motivoDescricao, bool avisarCliente = true}) async {
    await supabase.rpc(avisarCliente ? 'cancelar_pedido' : 'cancelar_pedido_sem_aviso', params: {
      'p_pedido_id': idVenda,
      'p_motivo_codigo': motivoCodigo,
      'p_motivo_descricao': motivoDescricao,
    });
  }

  /// Estorna um pagamento online (Mercado Pago) e cancela a venda em
  /// seguida — o estorno em si só o site sabe fazer (é ele quem guarda o
  /// access_token do Mercado Pago da loja, o app nunca tem esse token), por
  /// isso a chamada HTTP autenticada com a própria sessão do app em vez de
  /// um RPC direto. `cancelar()` (RPC já existente) cuida de repor estoque
  /// e recalcular métricas do cliente — não duplicado aqui.
  Future<void> estornarPagamentoOnline(String idVenda) async {
    final sessao = supabase.auth.currentSession;
    if (sessao == null) throw Exception('Sessão expirada — entre de novo.');

    final resposta = await http.post(
      Uri.parse('$kSiteBaseUrl/api/mercadopago/estornar'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${sessao.accessToken}'},
      body: jsonEncode({'pedidoId': idVenda}),
    );

    if (resposta.statusCode != 200) {
      final corpo = jsonDecode(resposta.body) as Map<String, dynamic>;
      throw Exception(corpo['erro']?.toString() ?? 'Não foi possível estornar o pagamento.');
    }

    await cancelar(idVenda, motivoCodigo: 'estorno_pagamento', motivoDescricao: 'Pagamento estornado via Mercado Pago');
  }

  /// Confirma retirada/entrega por código (iFood) — o trigger cuida de
  /// validar de verdade contra a API a partir daqui. `codigo_confirmacao_status`
  /// fica 'pendente' até a resposta do n8n chegar; a tela recarrega a venda
  /// depois de um pequeno delay pra mostrar o resultado.
  Future<void> confirmarComCodigo(String idVenda, String codigo) async {
    await supabase.from('pedidos').update({
      'codigo_confirmacao_valor': codigo,
      'codigo_confirmacao_status': 'pendente',
      'codigo_confirmacao_erro': null,
    }).eq('id', idVenda);
  }

  /// Pedidos específicos (não excluídos) — usado pra atualizar só o que
  /// mudou na lista em memória, sem recarregar a janela inteira. Id que não
  /// volta foi excluído (ou não existe).
  Future<List<Venda>> buscarPorIds(List<String> ids) async {
    if (ids.isEmpty) return [];
    final data = await supabase
        .from('pedidos')
        .select(_selectComItensECliente)
        .inFilter('id', ids)
        .isFilter('deleted_at', null);
    return (data as List).map((row) => _vendaFromRow(row as Map<String, dynamic>)).toList();
  }

  Future<Venda> buscarPorId(String idVenda) async {
    final data = await supabase
        .from('pedidos')
        .select(_selectComItensECliente)
        .eq('id', idVenda)
        .single();
    return _vendaFromRow(data);
  }

  /// Linha do tempo de status do pedido (`pedido_status_historico`, criada
  /// por trigger a cada mudança de `pedidos.status`, populada desde
  /// 02/09/2026). Ordenado do mais antigo pro mais recente — leitura de
  /// timeline é natural nessa direção.
  Future<List<EventoStatusPedido>> historicoStatus(String idVenda) async {
    final data = await supabase
        .from('pedido_status_historico')
        .select('status, criado_em')
        .eq('pedido_id', idVenda)
        .order('criado_em');
    return (data as List)
        .map((row) => (
              status: row['status'] as String,
              dataHora: DateTime.parse(row['criado_em'] as String).toLocal(),
            ))
        .toList();
  }

  /// Abate o valor usado do saldo (crédito interno) do cliente, registrando
  /// a movimentação no extrato (ver `registrar_movimentacao_saldo` no banco).
  Future<void> descontarSaldoCliente(String clienteId, double valorUsado, {String? pedidoId}) async {
    if (valorUsado <= 0) return;

    await supabase.rpc('registrar_movimentacao_saldo', params: {
      'p_cliente_id': clienteId,
      'p_tipo': 'debito',
      'p_valor': valorUsado,
      'p_motivo': 'Usado como pagamento em venda',
      'p_pedido_id': pedidoId,
    });
  }

  Venda _vendaFromRow(Map<String, dynamic> row) {
    final clienteRow = row['cliente'] as Map<String, dynamic>?;
    final metadata = (row['metadata'] as Map<String, dynamic>?) ?? {};
    // Pedidos importados do Kyte (canal_venda='kyte_historico') não têm
    // cliente_id de propósito — o nome fica só em texto livre no metadata,
    // nunca vinculado a um cadastro real.
    final nomeKyte = metadata['nome_cliente_kyte'] as String?;
    final cliente = clienteRow != null
        ? Cliente.fromSupabase(clienteRow)
        : Cliente(
            nome: nomeKyte?.trim().isNotEmpty == true ? nomeKyte! : 'Cliente não informado',
            celular: '',
            email: '',
            endereco: '',
            complemento: '',
            cpf: '',
            observacao: '',
            saldo: 0,
            pets: [],
          );
    final itensRows = (row['itens_pedido'] as List?) ?? [];

    final itens = itensRows.map((itemRow) {
      final produtoRow = itemRow['produtos'] as Map<String, dynamic>?;
      final produto = produtoRow != null
          ? Produto.fromSupabase(produtoRow)
          : Produto(
              nome: 'Produto removido',
              preco: 0,
              descricao: '',
              categoria: '',
              estoqueAtual: 0,
              estoqueMinimo: 0,
              imagemUrl: '',
              codigoBarras: '',
              custo: 0,
            );

      return ItemVenda(
        id: itemRow['id'] as String?,
        produto: produto,
        quantidade: (itemRow['quantidade'] as num?)?.toInt() ?? 0,
        precoUnitario: (itemRow['preco_unitario'] as num?)?.toDouble() ?? 0.0,
        // Custo histórico gravado no momento da venda — não o custo atual
        // do produto, que pode ter mudado desde então.
        custoUnitario: (itemRow['custo_unitario'] as num?)?.toDouble(),
        observacaoCliente: itemRow['observacao_cliente']?.toString(),
        sugestoesSubstituicao: (itemRow['sugestoes_substituicao'] as List?)?.cast<Map<String, dynamic>>(),
        grupoKitId: itemRow['grupo_kit_id'] as String?,
      );
    }).toList();

    Map<String, double>? pagamentosDetalhados;
    if (metadata['pagamentosDetalhados'] != null) {
      pagamentosDetalhados = Map<String, dynamic>.from(metadata['pagamentosDetalhados'])
          .map((k, v) => MapEntry(k, _numMeta(v)?.toDouble() ?? 0.0));
    }

    final marketplacePedidoRow = row['marketplace_pedidos'] as Map<String, dynamic>?;

    // Cupom: cupons_uso é a fonte de verdade do resgate (gravado por venda
    // do app, site e WhatsApp); metadata.cupomCodigo do site fica de reserva
    // (ex: pedido cancelado, que devolve o uso e apaga a linha).
    final usoCupom = ((row['cupons_uso'] as List?) ?? const []).cast<Map<String, dynamic>>().firstOrNull;
    final cupomRow = usoCupom?['cupons'] as Map<String, dynamic>?;
    final cupomCodigo = cupomRow?['codigo']?.toString() ?? metadata['cupomCodigo']?.toString();
    String? cupomRegra;
    final valorCupom = (cupomRow?['valor'] as num?)?.toDouble();
    if (valorCupom != null) {
      cupomRegra = cupomRow?['tipo_desconto'] == 'percentual'
          ? '${valorCupom.toStringAsFixed(valorCupom % 1 == 0 ? 0 : 1)}%'
          : 'R\$ ${valorCupom.toStringAsFixed(2).replaceAll('.', ',')}';
    }

    // Troco: o app grava metadata.troco/valorPago; o site grava só
    // metadata.trocoPara ("pagará com R$ X") — sem derivar daqui o troco
    // não aparecia pro entregador em pedido do site pago em dinheiro.
    final valorTotal = (row['valor_total'] as num?)?.toDouble() ?? 0.0;
    final trocoPara = _numMeta(metadata['trocoPara'])?.toDouble();
    final troco = _numMeta(metadata['troco'])?.toDouble() ??
        (trocoPara != null && trocoPara > valorTotal ? trocoPara - valorTotal : 0.0);
    final valorPago = _numMeta(metadata['valorPago'])?.toDouble() ?? trocoPara ?? 0.0;

    return Venda(
      idVenda: row['id'] as String?,
      numeroSequencial: (row['numero_sequencial'] as num?)?.toInt(),
      cliente: cliente,
      dataVenda: DateTime.tryParse(row['created_at'].toString())?.toLocal() ?? DateTime.now(),
      subtotal: (row['valor_produtos'] as num?)?.toDouble() ?? 0.0,
      desconto: (row['desconto'] as num?)?.toDouble() ?? 0.0,
      cupomId: usoCupom?['cupom_id'] as String?,
      cupomCodigo: cupomCodigo,
      cupomRegra: cupomRegra,
      saldoUsado: _numMeta(metadata['saldoUsado'])?.toDouble() ?? 0.0,
      petcashUsado: _numMeta(metadata['petcashAplicado'])?.toDouble() ?? 0.0,
      valorEntrega: (row['valor_entrega'] as num?)?.toDouble() ?? 0.0,
      entregaSelecionada: metadata['entregaSelecionada']?.toString() ?? '',
      valorTotal: valorTotal,
      valorPago: valorPago,
      troco: troco,
      metodoPagamento: row['tipo_pagamento']?.toString() ?? '',
      bandeiraCartao: row['bandeira_cartao']?.toString(),
      codigoAutorizacaoCartao: row['codigo_autorizacao_cartao']?.toString(),
      pagamentosDetalhados: pagamentosDetalhados,
      totalItens: itens.fold<int>(0, (soma, i) => soma + i.quantidade),
      // pedidos.custo_total só é gravado pelo banco quando o pedido fecha
      // (entregue + pago). Antes disso vem nulo: soma o custo dos itens,
      // senão a tela mostra "Custo dos produtos R$ 0,00" no pedido em andamento.
      custoTotal: (row['custo_total'] as num?)?.toDouble() ??
          itens.fold<double>(0, (soma, i) => soma + i.custoTotal),
      lucroTotal: (row['lucro_bruto'] as num?)?.toDouble() ?? 0.0,
      observacao: row['observacoes']?.toString() ?? '',
      itens: itens,
      status: row['status']?.toString() ?? StatusPedido.entregue,
      canalVenda: row['canal_venda']?.toString() ?? 'loja_fisica',
      vendedorId: row['vendedor_id'] as String?,
      motivoCancelamentoCodigo: row['motivo_cancelamento_codigo']?.toString(),
      motivoCancelamentoDescricao: row['motivo_cancelamento_descricao']?.toString(),
      canceladoPor: row['cancelado_por']?.toString(),
      marketplacePedidoId: marketplacePedidoRow?['id'] as String?,
      tipoEntregaMarketplace: row['tipo_entrega_marketplace']?.toString(),
      codigoConfirmacaoStatus: row['codigo_confirmacao_status']?.toString(),
      codigoConfirmacaoErro: row['codigo_confirmacao_erro']?.toString(),
      rastreioLatitude: (marketplacePedidoRow?['rastreio_latitude'] as num?)?.toDouble(),
      rastreioLongitude: (marketplacePedidoRow?['rastreio_longitude'] as num?)?.toDouble(),
      rastreioEtaEntrega: DateTime.tryParse(marketplacePedidoRow?['rastreio_eta_entrega']?.toString() ?? '')?.toLocal(),
      rastreioAtualizadoEm:
          DateTime.tryParse(marketplacePedidoRow?['rastreio_atualizado_em']?.toString() ?? '')?.toLocal(),
      separacaoStatus: marketplacePedidoRow?['separacao_status']?.toString(),
      separacaoErro: marketplacePedidoRow?['separacao_erro']?.toString(),
      numeroExibicaoMarketplace: marketplacePedidoRow?['numero_exibicao']?.toString(),
      pedidosClienteNaPlataforma: (marketplacePedidoRow?['pedidos_cliente_na_plataforma'] as num?)?.toInt(),
      telefoneLocalizador: marketplacePedidoRow?['telefone_localizador']?.toString(),
      telefoneLocalizadorExpiraEm:
          DateTime.tryParse(marketplacePedidoRow?['telefone_localizador_expira_em']?.toString() ?? '')?.toLocal(),
      codigoRetiradaExibicao: marketplacePedidoRow?['codigo_retirada_exibicao']?.toString(),
      codigoEntregaSalvo: (clienteRow?['codigos_entrega'] as Map?)?[row['canal_venda']]?.toString(),
      linkConfirmacaoEntrega: marketplacePedidoRow?['link_confirmacao_entrega']?.toString(),
      statusPagamento: row['status_pagamento']?.toString(),
      mercadoPagoPaymentTypeId: metadata['mercadoPagoPaymentTypeId']?.toString(),
      mercadoPagoInstallments: _numMeta(metadata['mercadoPagoInstallments'])?.toInt(),
      mercadoPagoPaymentId: metadata['mercadoPagoPaymentId']?.toString(),
      mercadoPagoRefundId: metadata['mercadoPagoRefundId']?.toString(),
      mercadoPagoEstornadoEm: DateTime.tryParse(metadata['estornadoEm']?.toString() ?? '')?.toLocal(),
      mercadoPagoTaxa: _numMeta(metadata['mercadoPagoTaxa'])?.toDouble(),
      estornoParcialPendente: _numMeta(metadata['estornoParcialPendente'])?.toDouble(),
      parcelasCartao: _numMeta(metadata['parcelas'])?.toInt(),
      jurosParcelamento: _numMeta(metadata['jurosParcelamento'])?.toDouble(),
      custoEmbalagem: (row['custo_embalagem_valor'] as num?)?.toDouble(),
      taxaMaquininha: (row['taxa_maquininha_valor'] as num?)?.toDouble(),
      custoEntregaReal: (row['custo_entrega_valor'] as num?)?.toDouble(),
      impostoVenda: (row['imposto_valor'] as num?)?.toDouble(),
      taxaComissaoMarketplace: (marketplacePedidoRow?['taxa_comissao'] as num?)?.toDouble(),
      taxaGatewayMarketplace: (marketplacePedidoRow?['taxa_gateway'] as num?)?.toDouble(),
      promocaoReembolsadaIfood: (marketplacePedidoRow?['incentivo_promocional_ifood'] as num?)?.toDouble(),
      taxaEntregaMarketplace: (marketplacePedidoRow?['taxa_entrega_marketplace'] as num?)?.toDouble(),
      taxaEntregaPagaMarketplace: (marketplacePedidoRow?['taxa_entrega_paga'] as num?)?.toDouble(),
      custoPromocaoPropriaIfood: (marketplacePedidoRow?['incentivo_promocional_loja'] as num?)?.toDouble(),
      custoPromocaoExterna: (marketplacePedidoRow?['incentivo_promocional_external'] as num?)?.toDouble(),
      custoPromocaoRede: (marketplacePedidoRow?['incentivo_promocional_chain'] as num?)?.toDouble(),
      taxaServicoCliente: (marketplacePedidoRow?['taxa_servico_cliente'] as num?)?.toDouble(),
      campanhaMarketplace: marketplacePedidoRow?['campanha_marketplace']?.toString(),
      cupomMarketplace: marketplacePedidoRow?['cupom_marketplace']?.toString(),
      politicaSubstituicao: marketplacePedidoRow?['politica_substituicao']?.toString(),
      entregadorTipo: marketplacePedidoRow?['entregador_tipo']?.toString(),
      agendado: marketplacePedidoRow?['agendado'] as bool? ?? false,
      entregaPrevistaInicio:
          DateTime.tryParse(marketplacePedidoRow?['entrega_prevista_inicio']?.toString() ?? '')?.toLocal(),
      entregaPrevistaFim:
          DateTime.tryParse(marketplacePedidoRow?['entrega_prevista_fim']?.toString() ?? '')?.toLocal(),
      agendadoManualmente: metadata['agendado'] as bool? ?? false,
      previsaoEntregaInicio: DateTime.tryParse(row['previsao_entrega_inicio']?.toString() ?? '')?.toLocal(),
      previsaoEntregaFim: DateTime.tryParse(row['previsao_entrega_fim']?.toString() ?? '')?.toLocal(),
      modalidadeEntrega: metadata['modalidadeEntrega']?.toString(),
      balcao: metadata['modalidade'] == 'balcao',
    );
  }
}

/// Número que vem do `metadata` (jsonb) de um pedido: pode ter sido gravado como número ou como texto
/// ("100"). Um só pedido com texto derrubava a lista inteira de vendas ("String is not a subtype of num?",
/// 26/11, pedido de teste com trocoPara "100").
num? _numMeta(dynamic v) {
  if (v == null) return null;
  if (v is num) return v;
  return num.tryParse(v.toString().trim().replaceAll(',', '.'));
}
