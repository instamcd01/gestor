/// Tipos de notificação — ver as triggers/jobs no banco (migrations
/// `trigger_notificacao_estoque_baixo`, `job_notificacao_pedido_parado`,
/// `job_notificacao_despesa_vencendo`, `trigger_notificacao_avaliacao_disputa_sync`,
/// `notificar_pedidos_atrasados_entrega`, `notifica_hora_de_sair_para_entrega`,
/// `notificar_pedidos_agendados_horario` (15 min antes e no início da janela),
/// `notificar_balanco_acoes_estoque_parado` (cron diário, 14 e 30 dias),
/// `notificar_carrinhos_abandonados`, `notificar_disputas_proximas_do_prazo`
/// — cron `*/5 * * * *`, `trigger_notificacao_nfe_pendente` em
/// `nfe_cache_distribuicao`), a Edge Function `guias-rascunho` (`guiaRascunho`)
/// o atendente virtual do WhatsApp (`whatsapp_atendente_chamar_dono`, `whatsappAtendimento`)
/// e, pra `erroSistema`,
/// `registrarErroSistema` no site (gestor-loja/src/lib/erros.ts) — insere
/// direto na tabela via service role, sem RPC própria; e o trigger
/// `alertar_falha_conta_whatsapp` (recibo "failed" da Meta por problema da
/// conta: pagamento pendente, bloqueio, limite, modelo pausado); e o cron
/// `food99-verificar-conexao` (`lojaDesconectada`/`lojaReconectada`).
/// São as únicas fontes que gravam nessa tabela.
class TipoNotificacao {
  static const estoqueBaixo = 'estoque_baixo';
  static const estoqueZerado = 'estoque_zerado';
  static const pedidoParado = 'pedido_parado';
  static const despesaVencendo = 'despesa_vencendo';
  static const despesaVencida = 'despesa_vencida';
  static const avaliacaoRecebida = 'avaliacao_recebida';
  static const disputaRecebida = 'disputa_recebida';
  static const disputaPrazoVencendo = 'disputa_prazo_vencendo';
  static const syncFalhou = 'sync_falhou';
  static const custoAlterado = 'custo_alterado';
  static const resultadoAjustePreco = 'resultado_ajuste_preco';
  static const novoPedido = 'novo_pedido';
  static const pedidoAtrasadoEntrega = 'pedido_atrasado_entrega';
  static const pedidoHoraSaidaEntrega = 'pedido_hora_saida_entrega';
  static const pedidoAgendadoHorario = 'pedido_agendado_horario'; // cron notificar_pedidos_agendados_horario, todo minuto
  static const pedidoAgendadoEmBreve = 'pedido_agendado_em_breve'; // mesmo cron, 15 min antes do início
  static const carrinhoAbandonado = 'carrinho_abandonado';
  static const clienteAtivoNoSite = 'cliente_ativo_no_site';
  static const erroSistema = 'erro_sistema';
  static const nfePendente = 'nfe_pendente';
  static const guiaRascunho = 'guia_rascunho';
  static const whatsappAtendimento = 'whatsapp_atendimento';
  static const dataEspecial = 'data_especial'; // cron datas-especiais-avisar, 08:00
  static const guiaImposto = 'guia_imposto';
  static const socialStatus = 'social_status'; // social_avisar_status: hora de pôr a arte no status do WhatsApp
  static const socialLembrete = 'social_lembrete'; // social_lembrete_diario, 18h: amanhã está sem post
  static const socialErro = 'social_erro'; // Edge Function social-publicar
  static const chefeResumo = 'chefe_resumo'; // chefe_avisar: resumo diário do chefe de gabinete (só dono e gerente)
  static const chefeResposta = 'chefe_resposta'; // chefe_enviar_resposta: o chefe respondeu na conversa do app
  static const avisoEquipe = 'aviso_equipe'; // equipe_avisar: cardápio do @lukz e robô da Hype (só dono e gerente)
  // cron food99-verificar-conexao (food99_verificar_conexao): app de lojista da 99 offline no horário da loja
  static const lojaDesconectada = 'marketplace_loja_desconectada';
  static const lojaReconectada = 'marketplace_loja_reconectada'; // fiscal_registrar_guia (guia do contador lida do e-mail pelo inari-fiscal)
}

/// Chaves de preferência de alerta (som/vibração) por categoria — não ligam/
/// desligam a notificação em si (isso é `NotificacaoProvider.habilitado`),
/// só como o app avisa quando ela chega com o app aberto (ver
/// `PushNotificationService`). Guardadas no mesmo jsonb, com a chave
/// `'<categoria>_som'`/`'<categoria>_vibracao'`.
class PreferenciaAlerta {
  static const som = 'som';
  static const vibracao = 'vibracao';

  static String chave(String categoria, String tipoAlerta) => '${categoria}_$tipoAlerta';
}

/// Uma categoria configurável no painel de preferências de notificação —
/// cobre 1 ou 2 `TipoNotificacao` (estoque baixo/zerado e despesa
/// vencendo/vencida compartilham a mesma chave, pois é o mesmo evento
/// de negócio em intensidades diferentes; não faz sentido separar).
class CategoriaNotificacao {
  final String chave;
  final String titulo;
  final String descricao;

  const CategoriaNotificacao({required this.chave, required this.titulo, required this.descricao});
}

const categoriasNotificacaoDisponiveis = [
  CategoriaNotificacao(
    chave: TipoNotificacao.novoPedido,
    titulo: 'Novo pedido',
    descricao: 'Quando um pedido é recebido, de qualquer canal (loja, iFood, site, WhatsApp).',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.estoqueBaixo,
    titulo: 'Estoque baixo ou zerado',
    descricao: 'Quando um produto atinge o estoque mínimo ou acaba.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.pedidoParado,
    titulo: 'Pedido parado',
    descricao: 'Quando um pedido fica mais de 15 minutos sem avançar.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.pedidoHoraSaidaEntrega,
    titulo: 'Hora de sair pra entrega',
    descricao: 'Quando o tempo restante até o prazo já é só o suficiente pra rodar a rota até o cliente.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.pedidoAgendadoEmBreve,
    titulo: 'Pedido agendado: faltam 15 min',
    descricao: 'Aviso pra separar e preparar a saída antes do horário de uma entrega ou retirada agendada.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.pedidoAgendadoHorario,
    titulo: 'Pedido agendado: chegou a hora',
    descricao: 'Quando começa o horário de uma entrega ou retirada agendada.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.pedidoAtrasadoEntrega,
    titulo: 'Entrega atrasada',
    descricao: 'Quando um pedido passa do prazo estimado de entrega da zona.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.despesaVencendo,
    titulo: 'Despesas a vencer ou vencidas',
    descricao: 'Aviso diário de despesas vencendo amanhã ou já vencidas.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.avaliacaoRecebida,
    titulo: 'Avaliação recebida',
    descricao: 'Quando um cliente avalia um pedido no marketplace.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.disputaRecebida,
    titulo: 'Disputa recebida',
    descricao:
        'Quando o marketplace abre uma contestação sobre um pedido, e de novo se faltar pouco pro prazo de resposta vencer.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.lojaDesconectada,
    titulo: 'Loja da 99 desconectada',
    descricao: 'Quando o app 99Food Loja fica offline no aparelho da loja por mais de 3 minutos no horário de funcionamento (a 99 tira a loja do ar). Repete a cada hora e avisa quando volta.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.syncFalhou,
    titulo: 'Falha ao sincronizar produto',
    descricao: 'Quando um produto falha ao sincronizar com o marketplace.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.nfePendente,
    titulo: 'Nota fiscal pendente de entrada',
    descricao: 'Quando a Sefaz entrega uma NF-e de fornecedor que ainda não teve entrada no estoque.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.custoAlterado,
    titulo: 'Custo do produto alterado',
    descricao: 'Quando o custo de um produto muda (ex: importação de nota fiscal) — avisa pra revisar o preço de venda.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.resultadoAjustePreco,
    titulo: 'Balanço das ações do estoque parado',
    descricao: '14 e 30 dias depois de um ajuste de preço, promoção ou aviso a clientes: quantos venderam e o lucro.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.whatsappAtendimento,
    titulo: 'WhatsApp: cliente chamando você',
    descricao: 'Quando o atendente virtual do WhatsApp passa um pedido pra você confirmar ou um cliente precisa de uma pessoa.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.carrinhoAbandonado,
    titulo: 'Carrinho abandonado',
    descricao: 'Quando um cliente adiciona produto ao carrinho e some por mais de 10 minutos, sem finalizar o pedido.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.clienteAtivoNoSite,
    titulo: 'Cliente entrou no site',
    descricao: 'Quando um cliente com conversa recente no WhatsApp (últimas 48h) entra ou se cadastra no site.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.guiaRascunho,
    titulo: 'Dica nova pro site',
    descricao: 'Quando um Reel educativo da loja vira rascunho de página no site, esperando você revisar e publicar.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.socialStatus,
    titulo: 'Hora do status do WhatsApp',
    descricao: 'No horário marcado, com a arte pronta pra você compartilhar no status.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.socialLembrete,
    titulo: 'Amanhã está sem post',
    descricao: 'Às 18h, quando não há post aprovado pro dia seguinte no Instagram.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.socialErro,
    titulo: 'Post que não saiu',
    descricao: 'Quando o Instagram recusa um post agendado.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.dataEspecial,
    titulo: 'Feriados e datas especiais',
    descricao: 'Alguns dias antes de feriados (pra escolher o horário), datas do mundo pet, datas de vendas e temporadas.',
  ),
  CategoriaNotificacao(
    chave: TipoNotificacao.erroSistema,
    titulo: 'Erro no site',
    descricao: 'Quando o site do catálogo tem um erro real pra investigar (agrupado — no máximo 1 por hora por erro).',
  ),
];

/// Notificação in-app (linha da tabela `notificacoes`). Gerada só por
/// triggers/jobs `SECURITY DEFINER` no banco — o app nunca insere aqui,
/// só lê e marca como lida.
class Notificacao {
  final String id;
  final String tipo;
  final String titulo;
  final String mensagem;
  final String? entidadeTipo; // 'produto' | 'pedido' | 'despesa'
  final String? entidadeId;
  final bool lida;
  final DateTime createdAt;

  Notificacao({
    required this.id,
    required this.tipo,
    required this.titulo,
    required this.mensagem,
    this.entidadeTipo,
    this.entidadeId,
    required this.lida,
    required this.createdAt,
  });

  factory Notificacao.fromSupabase(Map<String, dynamic> row) {
    return Notificacao(
      id: row['id'] as String,
      tipo: row['tipo']?.toString() ?? '',
      titulo: row['titulo']?.toString() ?? '',
      mensagem: row['mensagem']?.toString() ?? '',
      entidadeTipo: row['entidade_tipo']?.toString(),
      entidadeId: row['entidade_id']?.toString(),
      lida: row['lida'] as bool? ?? false,
      createdAt: DateTime.parse(row['created_at'].toString()),
    );
  }
}
