import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/venda.dart';
import '../providers/auth_provider.dart';
import '../providers/branding_provider.dart';
import '../providers/cliente_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/aviso_banner.dart';
import '../providers/historico_vendas_provider.dart';
import '../repositories/cancelamentos_ifood_repository.dart';
import '../repositories/venda_repository.dart';
import '../utils/canal_venda_utils.dart';
import '../utils/mensagem_entregador.dart';
import '../utils/mensagem_status_dialog.dart';
import '../utils/mensagens_status_pedido.dart';
import '../utils/previsao_entrega_utils.dart';
import '../utils/telefone_utils.dart';
import 'alterar_forma_pagamento_screen.dart';
import 'cliente_detalhes_screen.dart';
import 'editar_pedido_screen.dart';
import 'recibo_screen.dart';
import 'separacao_pedido_screen.dart';
import '../widgets/editar_pedido_menu.dart';
import '../widgets/reagendar_pedido_dialog.dart';
import '../widgets/nota_fiscal_card.dart';

class VendaDetalhesScreen extends StatefulWidget {
  final Venda venda;

  const VendaDetalhesScreen({super.key, required this.venda});

  @override
  State<VendaDetalhesScreen> createState() => _VendaDetalhesScreenState();
}

class _VendaDetalhesScreenState extends State<VendaDetalhesScreen> {
  late Venda _venda;
  bool _processando = false;
  late Future<List<EventoStatusPedido>> _historicoFuture;

  @override
  void initState() {
    super.initState();
    _venda = widget.venda;
    _historicoFuture = _venda.idVenda != null
        ? VendaRepository().historicoStatus(_venda.idVenda!)
        : Future.value(const []);
  }

  Future<void> _abrirWhatsApp(String numero) async {
    if (normalizarTelefoneBr(numero).isEmpty) return;
    final uri = Uri.parse(linkWhatsApp(numero));
    if (await canLaunchUrl(uri)) {
      // Sem isso, em alguns aparelhos o link abre numa webview dentro do
      // próprio Gestor em vez de abrir o WhatsApp de verdade.
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  /// Botão "Enviar mensagem" da AppBar — mensagem opcional sobre o status
  /// atual do pedido (mesmo diálogo reaproveitado nos cards da Fila de
  /// Pedidos, ver `mensagem_status_dialog.dart`).
  Future<void> _enviarMensagemStatus(String mensagemPadrao) =>
      enviarMensagemStatusWhatsApp(context, _venda, mensagemPadrao);

  /// Pedidos iFood vêm com um número de telefone mascarado (proxy 0800) —
  /// WhatsApp não funciona com ele, só ligação de voz. O código localizador
  /// (se a iFood mandou algum) fica só como texto de apoio na tela, já que
  /// não há garantia de que o discador do Android aceite DTMF automático via
  /// URI em todo aparelho/operadora.
  /// `;` no URI `tel:` é o separador de DTMF pós-discagem do Android (pede
  /// confirmação antes de enviar os tons) — com isso o discador já liga pro
  /// 0800 mascarado E envia o código do localizador, sem precisar digitar
  /// nada manualmente.
  Future<void> _ligarViaIfood(Venda venda) async {
    final numeroLimpo = venda.cliente.celular.replaceAll(RegExp(r'[^0-9]'), '');
    if (numeroLimpo.isEmpty) return;
    final localizador = venda.telefoneLocalizadorValido ? venda.telefoneLocalizador : null;
    final destino = localizador != null ? '$numeroLimpo;$localizador' : numeroLimpo;
    final uri = Uri.parse('tel:$destino');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  /// Prefere as coordenadas exatas do endereço de entrega (cadastradas pelo
  /// próprio cliente no app da iFood) quando existirem — muito mais confiável
  /// que buscar o texto do endereço, que pode não geolocalizar direito.
  Future<void> _abrirMapa(String endereco, {double? latitude, double? longitude}) async {
    final Uri uri;
    if (latitude != null && longitude != null) {
      uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$latitude,$longitude');
    } else {
      if (endereco.isEmpty) return;
      uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(endereco)}');
    }
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  /// Usado tanto no resumo fixo (topo) quanto no card "Pagamento" da aba —
  /// mesmo texto nos dois lugares, um método só pra não desalinhar depois.
  String _resumoFormaPagamento(Venda venda) => venda.resumoFormaPagamento;

  void _verRecibo() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ReciboScreen(venda: _venda)));
  }

  /// Motivos usados só se a consulta ao vivo (`_escolherMotivoCancelamentoIfood`)
  /// falhar — a iFood pede explicitamente pra nunca validar contra uma lista
  /// fixa (podem mudar/adicionar códigos), então isso é só uma rede de
  /// segurança pra não travar o cancelamento se a API estiver fora do ar.
  /// Códigos copiados da resposta real da API pra loja de Mercado (23/09) —
  /// a lista 501-512 da doc é de restaurante e o iFood recusa
  /// (ORDER_MOMENT_INCOMPATIBLE_WITH_CANCEL_CODE).
  static const _motivosCancelamentoIfoodFallback = [
    (codigo: '801', descricao: 'Problemas de sistema na loja'),
    (codigo: '503', descricao: 'Item indisponível/desatualizado'),
    (codigo: '815', descricao: 'A loja está passando por dificuldades internas'),
    (codigo: '805', descricao: 'A loja está sem entregadores disponíveis'),
    (codigo: '807', descricao: 'O pedido está fora da área de entrega'),
    (codigo: '804', descricao: 'O endereço está incompleto e o cliente não atende'),
    (codigo: '820', descricao: 'A entrega é em uma área de risco'),
    (codigo: '808', descricao: 'Suspeita de golpe ou trote'),
    (codigo: '818', descricao: 'O valor da taxa de entrega está errado'),
  ];

  /// Código gravado quando o iFood não permite mais cancelar e o lojista
  /// cancela só no gestor — o Status Sync Back (n8n) não chama o iFood.
  static const _codigoCanceladoSoNoGestor = 'cancelado_so_no_gestor';

  /// Pra pedidos de marketplace (iFood), pede o motivo do cancelamento —
  /// consulta os códigos válidos PRA ESSE PEDIDO ao vivo na API (via n8n,
  /// já que o app não tem as credenciais), em vez de uma lista fixa: a doc
  /// da iFood é explícita que os códigos podem mudar e não devem ser
  /// hardcoded. Cai pra `_motivosCancelamentoIfoodFallback` só se a consulta
  /// falhar (API fora do ar, timeout etc.) — não pode travar o cancelamento.
  /// Consulta OK com lista vazia = iFood não permite mais cancelar; aí só
  /// oferece cancelar localmente, avisando que o iFood não será informado.
  Future<({String codigo, String descricao})?> _escolherMotivoCancelamentoIfood() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    final marketplacePedidoId = _venda.marketplacePedidoId;

    List<({String codigo, String descricao})> motivos = _motivosCancelamentoIfoodFallback;
    bool usandoFallback = true;
    if (empresaId != null && marketplacePedidoId != null) {
      if (!mounted) return null;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );
      try {
        motivos = await CancelamentosIfoodRepository().buscarMotivosDisponiveis(
          empresaId: empresaId,
          marketplacePedidoId: marketplacePedidoId,
        );
        usandoFallback = false;
      } catch (_) {
        // Mantém o fallback — ver comentário acima.
      } finally {
        if (mounted) Navigator.pop(context);
      }
    }
    if (!mounted) return null;

    // Consulta funcionou mas veio vazia: o iFood não aceita mais cancelamento
    // desse pedido (ex: já concluído). Oferecer a lista padrão aqui só gerava
    // um cancelamento local que o iFood recusava.
    if (!usandoFallback && motivos.isEmpty) {
      final soNoGestor = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('iFood não permite cancelar'),
          content: const Text(
            'O iFood não aceita mais cancelamento deste pedido (provavelmente já foi concluído ou saiu para entrega). '
            'Se precisar, você pode cancelar só aqui no gestor: o estoque é devolvido, mas o iFood NÃO será avisado '
            'e o pedido continua valendo lá.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Cancelar só no gestor', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
      if (soNoGestor != true) return null;
      return (codigo: _codigoCanceladoSoNoGestor, descricao: 'Cancelado só no gestor (iFood não permitia mais cancelar)');
    }

    var selecionado = motivos.first;
    return showDialog<({String codigo, String descricao})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Motivo do cancelamento'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  usandoFallback
                      ? 'Esse pedido veio do iFood — não consegui consultar os motivos ao vivo, escolha da lista padrão.'
                      : 'Esse pedido veio do iFood — escolha o motivo que será informado a ele.',
                ),
                const SizedBox(height: 8),
                ...(motivos.map((motivo) => RadioListTile<String>(
                      contentPadding: EdgeInsets.zero,
                      title: Text(motivo.descricao),
                      value: motivo.codigo,
                      groupValue: selecionado.codigo,
                      onChanged: (_) => setDialogState(() => selecionado = motivo),
                    ))),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Voltar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, selecionado),
              child: const Text('Cancelar venda', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  /// Lista fechada da 99Food (Order API › Cancel Order). O roteiro de
  /// integração da 99 pede pra mapear o motivo de verdade — antes ia sempre
  /// 1080 ("outro"). 1060 só vale pra entrega feita pela loja.
  static const _motivosCancelamento99Food = [
    (codigo: '1010', descricao: 'Item em falta'),
    (codigo: '1020', descricao: 'Loja fechada'),
    (codigo: '1030', descricao: 'Loja muito cheia, sem condição de separar'),
    (codigo: '1040', descricao: 'Sem água ou energia'),
    (codigo: '1050', descricao: 'Cliente pediu o cancelamento'),
    (codigo: '1060', descricao: 'Sem entregador (entrega da loja)'),
    (codigo: '1080', descricao: 'Outro motivo'),
  ];

  Future<({String codigo, String descricao})?> _escolherMotivoCancelamento99Food() async {
    final entregaDaLoja = _venda.entregadorTipo == 'MERCHANT';
    final motivos = _motivosCancelamento99Food
        .where((m) => m.codigo != '1060' || entregaDaLoja)
        .toList();
    var selecionado = motivos.first;
    final controladorOutro = TextEditingController();
    return showDialog<({String codigo, String descricao})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Motivo do cancelamento'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Esse pedido veio da 99Food — escolha o motivo que será informado a ela.'),
                  const SizedBox(height: 8),
                  ...motivos.map((motivo) => RadioListTile<String>(
                        contentPadding: EdgeInsets.zero,
                        title: Text(motivo.descricao),
                        value: motivo.codigo,
                        groupValue: selecionado.codigo,
                        onChanged: (_) => setDialogState(() => selecionado = motivo),
                      )),
                  if (selecionado.codigo == '1080')
                    TextField(
                      controller: controladorOutro,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        labelText: 'Qual o motivo? (obrigatório)',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Voltar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              // A 99 recusa 1080 sem texto: só libera com o motivo escrito.
              onPressed: selecionado.codigo == '1080' && controladorOutro.text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(
                        ctx,
                        selecionado.codigo == '1080'
                            ? (codigo: '1080', descricao: controladorOutro.text.trim())
                            : selecionado,
                      ),
              child: const Text('Cancelar venda', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmarCancelamento() async {
    final ehIfood = _venda.canalVenda == 'ifood';
    final eh99Food = _venda.canalVenda == '99food';
    String? motivoCodigo;
    String? motivoDescricao;
    var avisarCliente = true;

    if (ehIfood) {
      final motivo = await _escolherMotivoCancelamentoIfood();
      if (motivo == null || !mounted) return;
      motivoCodigo = motivo.codigo;
      motivoDescricao = motivo.descricao;
    } else if (eh99Food) {
      final motivo = await _escolherMotivoCancelamento99Food();
      if (motivo == null || !mounted) return;
      motivoCodigo = motivo.codigo;
      motivoDescricao = motivo.descricao;
    } else {
      // Pedido explícito do usuário: sem isso, nenhum cancelamento manual
      // (a maioria dos casos) registrava motivo nenhum — a tela de detalhe
      // só mostrava "VENDA CANCELADA" sem dar pra saber depois se foi o
      // cliente que desistiu, produto em falta, etc. Campo opcional (não
      // trava quem só quer cancelar rápido), mas sempre grava um código
      // ('cancelado_pela_loja') pra já dar pra saber QUEM cancelou mesmo
      // sem texto — ver Venda.origemCancelamento.
      final controladorMotivo = TextEditingController();
      // Mesma regra do gatilho notificar_status_pedido: site e WhatsApp
      // sempre avisam; venda do app só quando é entrega.
      final clienteSeriaAvisado = _venda.canalVenda == 'site_proprio' ||
          _venda.canalVenda == 'whatsapp' ||
          (_venda.canalVenda == 'loja_fisica' &&
              _venda.entregaSelecionada.isNotEmpty &&
              _venda.entregaSelecionada != 'Retirada na Loja');
      final confirmou = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Cancelar venda'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Isso vai devolver os itens ao estoque, devolver o saldo do cliente usado (se houve) '
                'e marcar a venda como cancelada. Essa ação não pode ser desfeita.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controladorMotivo,
                maxLength: 200,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Motivo do cancelamento (opcional)',
                  hintText: 'Ex: cliente desistiu, produto em falta...',
                  border: OutlineInputBorder(),
                ),
              ),
              if (clienteSeriaAvisado)
                CheckboxListTile(
                  value: avisarCliente,
                  onChanged: (v) => setDialogState(() => avisarCliente = v ?? true),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Avisar o cliente pelo WhatsApp'),
                  subtitle: const Text('Desmarque pra pedido antigo, de teste ou duplicado.'),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Cancelar venda', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
        ),
      );
      if (confirmou != true || !mounted) return;
      motivoCodigo = 'cancelado_pela_loja';
      final texto = controladorMotivo.text.trim();
      motivoDescricao = texto.isEmpty ? null : texto;
    }

    if (_venda.idVenda == null || !mounted) return;

    final historicoProvider = Provider.of<HistoricoVendasProvider>(context, listen: false);
    setState(() => _processando = true);
    try {
      await historicoProvider.cancelarVenda(
        _venda.idVenda!,
        motivoCodigo: motivoCodigo,
        motivoDescricao: motivoDescricao,
        avisarCliente: avisarCliente,
      );
      if (!mounted) return;
      setState(() {
        _venda = _venda.copyWith(
          status: 'cancelado',
          motivoCancelamentoCodigo: motivoCodigo,
          motivoCancelamentoDescricao: motivoDescricao,
        );
        _historicoFuture = VendaRepository().historicoStatus(_venda.idVenda!);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(avisarCliente
              ? 'Venda cancelada. Estoque e saldo do cliente foram estornados.'
              : 'Venda cancelada sem avisar o cliente. Estoque e saldo foram estornados.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível cancelar a venda: $e')),
      );
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  /// Estorna o pagamento de verdade no Mercado Pago (dinheiro volta pro
  /// cliente) e cancela a venda em seguida — ver
  /// VendaRepository.estornarPagamentoOnline. Ação irreversível de dinheiro
  /// de verdade, por isso a confirmação explícita antes.
  Future<void> _confirmarEstorno() async {
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Estornar pagamento'),
        content: const Text(
          'Isso devolve o dinheiro pro cliente de verdade, através do Mercado Pago, e cancela a venda '
          '(devolvendo os itens ao estoque). Essa ação não pode ser desfeita. Confirmar?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Estornar', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmou != true || !mounted || _venda.idVenda == null) return;

    final historicoProvider = Provider.of<HistoricoVendasProvider>(context, listen: false);
    setState(() => _processando = true);
    try {
      await historicoProvider.estornarPagamentoOnline(_venda.idVenda!);
      if (!mounted) return;
      setState(() {
        _venda = _venda.copyWith(status: 'cancelado');
        _historicoFuture = VendaRepository().historicoStatus(_venda.idVenda!);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pagamento estornado e venda cancelada.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível estornar: $e')),
      );
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  /// Confirmação por código de retirada/entrega (iFood). O código digitado
  /// aqui dispara a validação de verdade contra a API via trigger no banco;
  /// como a resposta chega assíncrona (n8n), a tela espera um pouco e
  /// recarrega a venda pra mostrar o resultado — não é instantâneo.
  /// Botão de um toque só quando há código salvo e a última tentativa não
  /// falhou (se falhou, o cliente provavelmente mudou de código: só digitar).
  bool _mostrarCodigoSalvo(Venda venda) =>
      (venda.codigoEntregaSalvo?.isNotEmpty ?? false) && venda.codigoConfirmacaoStatus != 'invalido';

  /// [codigoPronto]: o código salvo do cliente (botão de um toque) — pula o
  /// diálogo. Sem ele, abre o campo pra digitar (cliente pode ter mudado).
  Future<void> _confirmarComCodigo({String? codigoPronto}) async {
    final controller = TextEditingController();
    final codigo = codigoPronto ?? await showDialog<String>(
      context: context,
      // Sem autofocus + sem fechar tocando fora: com o teclado aberto (via
      // autofocus) e o diálogo fechando por barrier-dismiss no mesmo frame,
      // bate num bug conhecido do framework do Flutter (assert
      // `_dependents.isEmpty` ao desativar o Overlay/IME) — só os botões
      // fecham o diálogo agora.
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmar com código'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: const InputDecoration(hintText: 'Código informado pelo cliente/entregador'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Confirmar')),
        ],
      ),
    );
    if (codigo == null || codigo.isEmpty || _venda.idVenda == null || !mounted) return;

    setState(() {
      _processando = true;
      _venda = _venda.copyWith(codigoConfirmacaoStatus: 'pendente');
    });
    try {
      final repo = VendaRepository();
      await repo.confirmarComCodigo(_venda.idVenda!, codigo);
      // O iFood responde pelo n8n em 4–20 s (às vezes mais de 1 min). Antes a
      // tela lia aos 3 s fixos, achava 'pendente' e dizia "Código inválido"
      // de um código certo (19/12). Agora espera o banco gravar valido/invalido.
      // A 99Food confere no próprio banco, então já volta na 1ª leitura.
      var vendaAtualizada = await repo.buscarPorId(_venda.idVenda!);
      final limite = DateTime.now().add(const Duration(seconds: 60));
      while (vendaAtualizada.codigoConfirmacaoStatus == 'pendente' && DateTime.now().isBefore(limite)) {
        await Future.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        vendaAtualizada = await repo.buscarPorId(_venda.idVenda!);
      }
      if (!mounted) return;
      setState(() => _venda = vendaAtualizada);
      final status = vendaAtualizada.codigoConfirmacaoStatus;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(status == 'valido'
            ? 'Código confirmado.'
            : status == 'invalido'
                ? (vendaAtualizada.codigoConfirmacaoErro ?? 'Código inválido, tente novamente.')
                : 'O ${vendaAtualizada.nomePlataforma} ainda não respondeu. Não digite de novo: '
                    'o resultado aparece aqui quando chegar (atualize a tela em instantes).'),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Não foi possível validar o código.')));
      }
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  /// Recarrega a venda do banco pra checar se o webhook do Mercado Pago já
  /// confirmou um Pix/cartão que ainda estava pendente — a tela não tem
  /// realtime, então sem isso o lojista só saberia fechando e reabrindo (ou
  /// puxando a Fila de Pedidos pra atualizar) em vez de conferir aqui mesmo.
  Future<void> _verificarPagamentoAgora() async {
    if (_venda.idVenda == null) return;
    setState(() => _processando = true);
    try {
      final atualizada = await VendaRepository().buscarPorId(_venda.idVenda!);
      if (!mounted) return;
      setState(() => _venda = atualizada);
      if (!atualizada.aguardandoPagamento && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pagamento confirmado!')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível verificar agora: $e')),
      );
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  /// Abre a tela de troca de forma de pagamento e recarrega a venda se algo
  /// mudou de fato (`AlterarFormaPagamentoScreen` só retorna `true` quando
  /// salvou com sucesso).
  Future<void> _alterarFormaPagamento(Venda venda) async {
    if (venda.idVenda == null) return;
    final alterou = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => AlterarFormaPagamentoScreen(venda: venda)),
    );
    if (alterou != true || !mounted) return;
    final atualizada = await VendaRepository().buscarPorId(venda.idVenda!);
    if (!mounted) return;
    setState(() => _venda = atualizada);
  }

  /// Depois de editar pelo menu (entrega, pago, voltar status).
  Future<void> _recarregarVenda() async {
    if (_venda.idVenda == null) return;
    final atualizada = await VendaRepository().buscarPorId(_venda.idVenda!);
    if (!mounted) return;
    setState(() => _venda = atualizada);
  }

  /// Agendar/mudar horário depois de criado — recarrega pra mostrar a janela nova.
  Future<void> _reagendar() async {
    if (_venda.idVenda == null || !await reagendarPedido(context, _venda) || !mounted) return;
    final atualizada = await VendaRepository().buscarPorId(_venda.idVenda!);
    if (!mounted) return;
    setState(() => _venda = atualizada);
  }

  /// Editar itens (faltou produto, cliente trocou): salva, devolve a
  /// diferença no Mercado Pago se foi pago online e oferece avisar o
  /// cliente com a lista nova.
  Future<void> _editarPedido() async {
    final atualizada = await Navigator.push<Venda>(
      context,
      MaterialPageRoute(builder: (_) => EditarPedidoScreen(venda: _venda)),
    );
    if (atualizada == null || !mounted) return;
    setState(() {
      _venda = atualizada;
      _historicoFuture = VendaRepository().historicoStatus(_venda.idVenda!);
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pedido atualizado.')));

    double? estornado;
    if ((atualizada.estornoParcialPendente ?? 0) > 0) {
      estornado = await _estornarDiferenca();
      if (!mounted) return;
    }
    await enviarMensagemStatusWhatsApp(context, _venda, mensagemPedidoAlterado(_venda, estornado: estornado));
  }

  /// Devolve no Mercado Pago a diferença de um pedido pago online editado
  /// pra menos. Devolve o valor estornado, ou null se não estornou (fica o
  /// banner com o botão pra tentar depois).
  Future<double?> _estornarDiferenca() async {
    final valor = _venda.estornoParcialPendente ?? 0;
    final auth = context.read<AuthProvider>();
    if (valor <= 0 || _venda.idVenda == null) return null;
    if (!(auth.isDono || auth.isGerente)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('A diferença do pagamento online precisa ser devolvida por um dono ou gerente.'),
      ));
      return null;
    }
    final moeda = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Devolver a diferença'),
        content: Text('Devolver ${moeda.format(valor)} pro cliente pelo Mercado Pago? O pedido continua valendo com os itens novos.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Depois')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Devolver')),
        ],
      ),
    );
    if (confirmou != true || !mounted) return null;

    setState(() => _processando = true);
    try {
      await VendaRepository().estornarDiferenca(_venda.idVenda!, valor);
      final atualizada = await VendaRepository().buscarPorId(_venda.idVenda!);
      if (!mounted) return valor;
      setState(() => _venda = atualizada);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${moeda.format(valor)} devolvidos pelo Mercado Pago.')));
      return valor;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível devolver: $e')));
      }
      return null;
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  Future<void> _abrirRastreioNoMapa() async {
    final lat = _venda.rastreioLatitude;
    final lng = _venda.rastreioLongitude;
    if (lat == null || lng == null) return;
    final uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  @override
  Widget build(BuildContext context) {
    final venda = _venda;
    final currencyFormat = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final temEntrega = venda.temEntrega;
    // Custo/lucro/margem — vendedor não vê, nem o card interno nem por item.
    final podeVerFinancas = context.watch<AuthProvider>().podeVerFinancas;
    final authProvider = context.watch<AuthProvider>();
    final podeEstornar = authProvider.isDono || authProvider.isGerente;
    final cancelada = venda.cancelada;

    // Antes era 1 ListView só com tudo empilhado — difícil de escanear
    // rápido quando o que importa muda conforme o papel de quem olha
    // (vendedor só quer telefone/endereço pra despachar, dono também quer
    // conferir pagamento/financeiro). Pedido explícito do usuário: manter
    // status/total sempre visíveis no topo (não dependem de aba nenhuma) e
    // separar o resto em abas por assunto, mesmo padrão de
    // `cliente_detalhes_screen.dart` (`DefaultTabController`/`TabBar`), só
    // que com a área fixa fora da AppBar, entre ela e as abas.
    final abas = <Tab>[
      const Tab(text: 'Itens'),
      const Tab(text: 'Cliente'),
      const Tab(text: 'Pagamento'),
      const Tab(text: 'Histórico'),
      if (podeVerFinancas) const Tab(text: 'Financeiro'),
    ];
    final conteudoAbas = <Widget>[
      // Custo/lucro por item saiu daqui — vendedor via mesmo sem poder ver
      // finanças, e mistura preço de venda (o que interessa pra montar/
      // conferir o pedido) com margem (informação sensível). Foi pra dentro
      // da aba Financeiro junto do resto do que só quem tem permissão vê.
      _abaItens(venda, currencyFormat),
      _abaCliente(venda, temEntrega),
      // Pedido explícito do usuário: o resumo (canal/data) fica fixo acima
      // das abas, mas o detalhamento completo de valores (subtotal/
      // descontos/cupons/entrega) mora aqui, junto da forma de pagamento.
      _abaPagamento(venda, currencyFormat, podeEstornar, temEntrega, authProvider.isDono),
      _abaHistorico(venda),
      if (podeVerFinancas) _abaFinanceiro(venda, currencyFormat),
    ];

    // null pra status sem mensagem definida (aguardando_pagamento,
    // aguardando_conciliacao) ou pra "pronto" fora de retirada — decisão do
    // usuário (19/09). Pedido iFood também fica de fora: telefone mascarado
    // pela iFood não recebe WhatsApp (ver aviso já existente na aba Cliente).
    final mensagemStatus = venda.ehPlataformaDelivery ? null : mensagemPadraoStatus(venda, venda.status, nomeLoja: context.read<BrandingProvider>().nomeEmpresa);

    return Scaffold(
      appBar: AppBar(
        title: Text('Venda - ${venda.cliente.nome}'),
        actions: [
          if (mensagemStatus != null)
            IconButton(
              icon: const Icon(Icons.chat_bubble_outline),
              tooltip: 'Enviar mensagem ao cliente',
              onPressed: () => _enviarMensagemStatus(mensagemStatus),
            ),
          if (venda.podeEditarItens)
            IconButton(
              icon: const Icon(Icons.edit_note),
              tooltip: 'Editar itens do pedido',
              onPressed: _processando ? null : _editarPedido,
            ),
          if (venda.podeReagendar)
            IconButton(
              icon: const Icon(Icons.event_outlined),
              tooltip: venda.agendadoManualmente ? 'Mudar horário' : 'Agendar entrega/retirada',
              onPressed: _processando ? null : _reagendar,
            ),
          if (venda.temEntrega && !cancelada)
            IconButton(
              icon: const Icon(Icons.delivery_dining),
              tooltip: 'Copiar dados pro entregador',
              onPressed: () => copiarMensagemEntregador(context, venda),
            ),
          if (!_processando) MenuEditarPedido(venda: venda, aoAlterar: _recarregarVenda),
          IconButton(
            icon: const Icon(Icons.receipt_long),
            tooltip: 'Ver recibo',
            onPressed: _verRecibo,
          ),
          // Estorno é dinheiro voltando de verdade pro cliente (diferente de
          // cancelar um pedido pago na entrega, que nunca chegou a cobrar) —
          // só faz sentido pra venda paga online, e só dono/gerente decide
          // isso, mesma restrição já aplicada no endpoint que faz o estorno.
          if (!cancelada && venda.pagoOnline && podeEstornar)
            IconButton(
              icon: const Icon(Icons.undo),
              tooltip: 'Estornar pagamento',
              onPressed: _processando ? null : _confirmarEstorno,
            ),
          if (!cancelada)
            IconButton(
              icon: const Icon(Icons.cancel_outlined),
              tooltip: 'Cancelar venda',
              onPressed: _processando ? null : _confirmarCancelamento,
            ),
        ],
      ),
      body: DefaultTabController(
        length: abas.length,
        child: Stack(
          children: [
            Opacity(
              opacity: cancelada ? 0.6 : 1,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                    child: Column(
                      children: [
                        if (cancelada) _bannerCancelada(),
                        if (!cancelada && venda.pagoOnline) _bannerPagoOnline(),
                        if (!cancelada && (venda.estornoParcialPendente ?? 0) > 0) ...[
                          AvisoBanner(
                            tipo: TipoAviso.alerta,
                            icone: Icons.undo,
                            texto: 'Pedido editado: ${currencyFormat.format(venda.estornoParcialPendente)} '
                                'ainda não voltaram pro cliente no Mercado Pago.',
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: _processando ? null : _estornarDiferenca,
                              icon: const Icon(Icons.undo, size: 16),
                              label: const Text('Devolver a diferença'),
                            ),
                          ),
                        ],
                        if (!cancelada && venda.aguardandoPagamento) ...[
                          _bannerAguardandoPagamento(),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: _processando ? null : _verificarPagamentoAgora,
                                icon: const Icon(Icons.refresh, size: 16),
                                label: const Text('Verificar pagamento agora'),
                              ),
                            ),
                          ),
                        ],
                        // Resumo fixo: só o essencial pra identificar o
                        // pedido de relance (canal + quando foi criado) e o
                        // valor principal — o detalhamento completo
                        // (subtotal/descontos/cupons/entrega) mora na aba
                        // Pagamento agora, pedido explícito do usuário.
                        Row(
                          children: [
                            Icon(iconeCanalVenda(venda.canalVenda),
                                size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${rotuloCanalVenda(venda.canalVenda)} • '
                                '${DateFormat('dd/MM/yyyy HH:mm').format(venda.dataVenda)}',
                                style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('Total',
                                style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                            Text(
                              currencyFormat.format(venda.valorTotal),
                              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Icon(Icons.payment, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                _resumoFormaPagamento(venda),
                                style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        const Divider(height: 1),
                      ],
                    ),
                  ),
                  TabBar(
                    tabs: abas,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    labelColor: Theme.of(context).colorScheme.primary,
                    unselectedLabelColor: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  Expanded(child: TabBarView(children: conteudoAbas)),
                ],
              ),
            ),
            if (_processando)
              Container(
                color: Colors.black26,
                child: const Center(child: CircularProgressIndicator()),
              ),
          ],
        ),
      ),
      bottomNavigationBar: (!cancelada && venda.proximoStatus != null)
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _processando ? null : _avancarStatus,
                    icon: const Icon(Icons.arrow_forward),
                    label: Text('Marcar: ${StatusPedido.rotulo(venda.proximoStatus!, retirada: !venda.temEntrega)}'),
                  ),
                ),
              ),
            )
          : null,
    );
  }

  /// Mesma ação/RPC de `fila_pedidos_screen._avancarStatus` — faltava dar
  /// pra avançar o status direto daqui, sem precisar voltar pra Fila de
  /// Pedidos pra fazer a mesma coisa que já se está olhando aqui.
  Future<void> _avancarStatus() async {
    final proximo = _venda.proximoStatus;
    if (proximo == null || _venda.idVenda == null) return;

    setState(() => _processando = true);
    try {
      await Provider.of<HistoricoVendasProvider>(context, listen: false)
          .avancarStatusPedido(_venda.idVenda!, proximo);
      if (!mounted) return;
      setState(() {
        _venda = _venda.copyWith(status: proximo);
        _historicoFuture = VendaRepository().historicoStatus(_venda.idVenda!);
      });
    } catch (e) {
      if (!mounted) return;
      final mensagem = e is PostgrestException ? e.message : e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível atualizar o pedido: $mensagem')),
      );
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  Widget _abaItens(Venda venda, NumberFormat currencyFormat) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (venda.idVenda != null) NotaFiscalCard(pedidoId: venda.idVenda!, pedidoCancelado: venda.cancelada),
        if (venda.ehPlataformaDelivery && venda.marketplacePedidoId != null && !venda.cancelada && !venda.finalizada)
          _cardSeparacaoPedido(venda),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Text(
            'Itens (${venda.itens.length})',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ),
        if (venda.itens.isEmpty)
          _card(child: const Text('Nenhum item encontrado.', style: TextStyle(color: Colors.grey)))
        else
          // Custo/lucro por item foi pra aba Financeiro (junto do resto que
          // só quem tem permissão vê) — aqui é só o que qualquer um precisa
          // pra montar/conferir o pedido.
          ...venda.itens.map((item) => _itemCard(item, currencyFormat)),
        if (venda.observacao.isNotEmpty)
          _card(
            titulo: 'Observações',
            child: Text(venda.observacao, style: const TextStyle(fontStyle: FontStyle.italic)),
          ),
      ],
    );
  }

  /// Abre a ficha do cliente — usa a versão da lista de clientes (mais
  /// completa: saldo, pets, vínculos) quando já está carregada, senão a que
  /// veio no pedido.
  void _abrirCadastroCliente(Venda venda) {
    final id = venda.cliente.idCliente;
    if (id == null) return;
    final daLista = context.read<ClientProvider>().clientes.where((c) => c.idCliente == id).firstOrNull;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ClienteDetalhesScreen(cliente: daLista ?? venda.cliente)),
    );
  }

  Widget _abaCliente(Venda venda, bool temEntrega) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // Atalho pro cadastro (pedido do usuário 09/10). Pedido sem cadastro
        // (histórico Kyte, iFood sem cliente identificado) não tem pra onde ir.
        if (venda.cliente.idCliente != null)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(venda.cliente.nome, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Ver cadastro do cliente'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _abrirCadastroCliente(venda),
            ),
          ),
        _card(
          titulo: venda.retirada ? 'Retirada' : 'Entrega',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (temPrevisaoEntrega(venda))
                _linhaInfo(Icons.schedule, labelPrevisaoEntrega(venda), formatarPrevisaoEntrega(venda)),
              if (venda.cliente.cpf.isNotEmpty) _linhaInfo(Icons.badge_outlined, 'CPF', venda.cliente.cpf),
              if (venda.cliente.cnpj.isNotEmpty) _linhaInfo(Icons.badge_outlined, 'CNPJ', venda.cliente.cnpj),
              if (venda.cliente.celular.isNotEmpty)
                _linhaComAcao(
                  icon: Icons.phone,
                  label: 'Telefone',
                  valor: venda.cliente.celular,
                  iconAcao: venda.ehMarketplace ? Icons.call : Icons.chat,
                  corAcao: venda.ehMarketplace ? Theme.of(context).colorScheme.primary : Colors.green,
                  onTap: venda.ehMarketplace
                      ? () => _ligarViaIfood(venda)
                      : () => _abrirWhatsApp(venda.cliente.telefoneKyte ?? venda.cliente.celular),
                ),
              if (venda.ehMarketplace && venda.cliente.celular.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 28, bottom: 4),
                  child: Text(
                    venda.telefoneLocalizador != null
                        ? (venda.telefoneLocalizadorValido
                            ? 'Número mascarado pela iFood — o discador já vai enviar o código automaticamente após ligar.'
                            : 'Número mascarado pela iFood — o código de acesso já expirou, a ligação pode não completar.')
                        : 'Número mascarado pela iFood — não funciona pra WhatsApp, só ligação.',
                    style: TextStyle(
                      fontSize: 11,
                      color: (venda.telefoneLocalizador != null && !venda.telefoneLocalizadorValido)
                          ? AppTheme.tomAdaptavel(Colors.orange, Theme.of(context).brightness)
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (temEntrega && venda.cliente.enderecoCompleto.isNotEmpty)
                _linhaComAcao(
                  icon: Icons.location_on,
                  label: 'Endereço',
                  valor: venda.cliente.enderecoExibicao,
                  iconAcao: Icons.map,
                  corAcao: Theme.of(context).colorScheme.primary,
                  onTap: () => _abrirMapa(
                    // enderecoCompleto (sem complemento) de propósito — só
                    // usado quando não tem lat/long cacheada, e texto livre
                    // tipo "apto 302" pode confundir a busca do Maps.
                    venda.cliente.enderecoCompleto,
                    latitude: venda.cliente.latitude,
                    longitude: venda.cliente.longitude,
                  ),
                  ultima: true,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _abaPagamento(
    Venda venda,
    NumberFormat currencyFormat,
    bool podeEstornar,
    bool temEntrega,
    bool isDono,
  ) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // Detalhamento completo (subtotal/descontos/cupons/entrega) — o
        // resumo fixo acima das abas mostra só o total, pedido explícito do
        // usuário pra não poluir o que fica sempre visível.
        _card(
          titulo: 'Valores',
          child: Column(
            children: [
              _linhaValor('Subtotal', venda.subtotal, currencyFormat),
              if (venda.desconto > 0)
                _linhaValor(
                  venda.cupomCodigo != null
                      ? 'Cupom ${venda.cupomCodigo}${venda.cupomRegra != null ? ' (${venda.cupomRegra})' : ''}'
                      : venda.campanhaMarketplace != null
                          ? 'Desconto (${venda.campanhaMarketplace})'
                          : venda.canalVenda == 'loja_fisica'
                              ? 'Desconto manual'
                              : 'Desconto',
                  -venda.desconto,
                  currencyFormat,
                  cor: Colors.red,
                ),
              if (venda.desconto > 0 && venda.ehPlataformaDelivery && (venda.promocaoReembolsadaIfood ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 2),
                  child: Text(
                    'Custeado pela ${venda.nomePlataforma}: ${currencyFormat.format(venda.promocaoReembolsadaIfood)}',
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              if (venda.desconto > 0 && venda.ehPlataformaDelivery && (venda.custoPromocaoPropriaIfood ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 2),
                  child: Text(
                    'Custeado pela loja: ${currencyFormat.format(venda.custoPromocaoPropriaIfood)}',
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              if (venda.desconto > 0 && venda.ehMarketplace && (venda.custoPromocaoExterna ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 2),
                  child: Text(
                    'Custeado por patrocinador externo: ${currencyFormat.format(venda.custoPromocaoExterna)}',
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              if (venda.desconto > 0 && venda.ehMarketplace && (venda.custoPromocaoRede ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 2),
                  child: Text(
                    'Custeado pela rede de lojas: ${currencyFormat.format(venda.custoPromocaoRede)}',
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              if (venda.saldoUsado > 0)
                _linhaValor('Saldo utilizado', -venda.saldoUsado, currencyFormat, cor: Colors.red),
              if (venda.petcashUsado > 0)
                _linhaValor('PetCash utilizado', -venda.petcashUsado, currencyFormat, cor: Colors.red),
              if (temEntrega)
                _linhaValor(
                  venda.entregaSelecionada.isNotEmpty ? 'Entrega (${venda.entregaSelecionada})' : 'Entrega',
                  venda.valorEntrega,
                  currencyFormat,
                  cor: Theme.of(context).colorScheme.primary,
                ),
              if (venda.jurosParcelamento != null && venda.jurosParcelamento! > 0)
                _linhaValor(
                  'Juros do parcelamento (${venda.parcelasCartao}x)',
                  venda.jurosParcelamento!,
                  currencyFormat,
                  cor: Theme.of(context).colorScheme.primary,
                ),
              const Divider(height: 20),
              _linhaValor('Valor Total', venda.valorTotal, currencyFormat, destaque: true),
              _linhaValor('Valor Pago', venda.valorPago, currencyFormat),
              if (venda.troco > 0) _linhaValor('Troco', venda.troco, currencyFormat),
            ],
          ),
        ),
        if (venda.taxaServicoCliente != null && venda.taxaServicoCliente! > 0)
          Padding(
            padding: const EdgeInsets.only(top: 0, bottom: 8),
            child: Text(
              'Taxa de serviço da ${venda.nomePlataforma}: ${currencyFormat.format(venda.taxaServicoCliente)} '
              '(receita da ${venda.nomePlataforma}, não da loja)',
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),

        _card(
          titulo: 'Pedido',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (venda.numeroExibicaoMarketplace != null)
                _linhaInfo(Icons.confirmation_number_outlined, 'Número do pedido (${venda.nomePlataforma})',
                    '#${venda.numeroExibicaoMarketplace}'),
              // 99Food: handover_code (código de entrega/coleta) e handover_page_url (confirmação de entrega).
              if (venda.canalVenda == '99food' && (venda.codigoRetiradaExibicao ?? '').isNotEmpty)
                _linhaInfo(Icons.qr_code_2, 'Código de entrega (99Food)', venda.codigoRetiradaExibicao!),
              _linhaInfo(Icons.receipt_long, 'ID da Venda', venda.idVenda ?? '-'),
            ],
          ),
        ),

        _card(
          titulo: 'Pagamento',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _linhaInfo(Icons.payment, 'Forma de Pagamento', _resumoFormaPagamento(venda)),
              if (venda.bandeiraCartao != null) _linhaInfo(Icons.credit_card, 'Bandeira', venda.bandeiraCartao!),
              if (venda.valorParcelaCartao != null)
                _linhaInfo(
                  Icons.credit_card,
                  'Parcelamento',
                  '${venda.parcelasCartao}x de ${currencyFormat.format(venda.valorParcelaCartao)}',
                ),
              // IDs técnicos do Mercado Pago — só quem pode estornar
              // (dono/gerente) precisa disso, e só serve pra buscar o
              // pagamento no painel deles em caso de dúvida/disputa.
              if (podeEstornar && venda.mercadoPagoPaymentId != null)
                _linhaInfo(Icons.tag, 'ID pagamento (Mercado Pago)', venda.mercadoPagoPaymentId!),
              if (podeEstornar && venda.mercadoPagoRefundId != null)
                _linhaInfo(Icons.tag, 'ID estorno (Mercado Pago)', venda.mercadoPagoRefundId!),
              // Pedido já concluído: só corrige quem é dono da empresa (a
              // função no banco também rejeita, esse gate é só pra não
              // oferecer um botão que vai dar erro pra quem não pode usar).
              // Vendas em andamento (não concluídas) já têm essa troca no
              // botão "Forma de pagamento" da Fila de Pedidos — aqui é só a
              // correção pós-entrega. Qualquer canal cobrado na entrega
              // (mesmo critério do botão da Fila), não só loja física.
              if (isDono &&
                  venda.status == StatusPedido.entregue &&
                  venda.formaPagamentoEditavel) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _alterarFormaPagamento(venda),
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: const Text('Corrigir forma de pagamento'),
                ),
              ],
            ],
          ),
        ),

        if (venda.pagamentosDetalhados != null && venda.pagamentosDetalhados!.isNotEmpty)
          _card(
            titulo: 'Pagamentos Detalhados',
            child: Column(
              children: venda.pagamentosDetalhados!.entries
                  .map((entry) => _linhaValor(entry.key, entry.value, currencyFormat))
                  .toList(),
            ),
          ),

        if (venda.ehPlataformaDelivery && !venda.cancelada && !venda.finalizada) _cardMarketplaceAcompanhamento(venda),
      ],
    );
  }

  /// Data/hora de cada etapa do pedido — não existia nenhum registro disso
  /// antes de hoje (`pedido_status_historico`, populado por trigger a cada
  /// mudança de `pedidos.status`). Pedidos de antes dessa tabela existir só
  /// têm 1 entrada (o status atual, na data de criação) — limitação
  /// conhecida, não dá pra reconstruir transições que já aconteceram.
  Widget _abaHistorico(Venda venda) {
    return FutureBuilder<List<EventoStatusPedido>>(
      future: _historicoFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Não foi possível carregar o histórico: ${snapshot.error}'),
            ),
          );
        }
        final eventos = snapshot.data ?? const [];
        if (eventos.isEmpty) {
          return const Center(child: Text('Sem histórico disponível.', style: TextStyle(color: Colors.grey)));
        }
        final dateFormat = DateFormat('dd/MM/yyyy • HH:mm');
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: eventos.length,
          itemBuilder: (context, index) {
            final evento = eventos[index];
            final ultimo = index == eventos.length - 1;
            final cor = ultimo ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant;
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Column(
                    children: [
                      Container(
                        width: 14,
                        height: 14,
                        margin: const EdgeInsets.only(top: 3),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: ultimo ? cor : Colors.transparent,
                          border: Border.all(color: cor, width: 2),
                        ),
                      ),
                      if (!ultimo)
                        Expanded(
                          child: Container(width: 2, color: Theme.of(context).colorScheme.outlineVariant),
                        ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            StatusPedido.rotulo(evento.status),
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: ultimo ? FontWeight.bold : FontWeight.w600,
                              color: ultimo ? Theme.of(context).colorScheme.onSurface : null,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            dateFormat.format(evento.dataHora),
                            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _abaFinanceiro(Venda venda, NumberFormat currencyFormat) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _cardInterno(venda, currencyFormat),
        if (venda.itens.isNotEmpty) _cardLucroPorItem(venda, currencyFormat),
      ],
    );
  }

  /// Custo/lucro/margem por item — vivia dentro do card de cada item na aba
  /// Itens (visível pra qualquer um que tivesse permissão), mudou pra cá a
  /// pedido do usuário: aba Itens agora é só o que serve pra montar/conferir
  /// o pedido, financeiro fica todo junto numa aba só.
  Widget _cardLucroPorItem(Venda venda, NumberFormat currencyFormat) {
    final brightness = Theme.of(context).brightness;
    final corVerde = AppTheme.tomAdaptavel(Colors.green, brightness);
    final corVermelho = AppTheme.tomAdaptavel(Colors.red, brightness);
    return _card(
      titulo: 'Lucro por Item',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in venda.itens) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      '${item.quantidade}x ${item.produto.nome}',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'custo ${currencyFormat.format(item.custoUnitario * item.quantidade)}',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '${item.lucroTotal >= 0 ? '+' : ''}${currencyFormat.format(item.lucroTotal)} '
                  '(${item.margemPercentual.toStringAsFixed(0)}%)',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: item.lucroTotal >= 0 ? corVerde : corVermelho,
                  ),
                ),
              ),
            ),
            if (item != venda.itens.last) const Divider(height: 12),
          ],
        ],
      ),
    );
  }

  Widget _cardMarketplaceAcompanhamento(Venda venda) {
    final dateFormat = DateFormat('dd/MM HH:mm');
    return _card(
      titulo: 'Acompanhamento ${venda.nomePlataforma}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (venda.temRastreio) ...[
            InkWell(
              onTap: _abrirRastreioNoMapa,
              child: Row(
                children: [
                  Icon(Icons.location_on, size: 18, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      venda.rastreioEtaEntrega != null
                          ? 'Rastreio: chegada prevista ${dateFormat.format(venda.rastreioEtaEntrega!)}'
                          : 'Ver posição do entregador no mapa',
                      style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600),
                    ),
                  ),
                  Icon(Icons.open_in_new, size: 16, color: Theme.of(context).colorScheme.primary),
                ],
              ),
            ),
            if (venda.rastreioAtualizadoEm != null)
              Padding(
                padding: const EdgeInsets.only(top: 2, left: 26),
                child: Text(
                  'Atualizado às ${dateFormat.format(venda.rastreioAtualizadoEm!)}',
                  style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            const SizedBox(height: 10),
          ] else
            Text(
              venda.entregadorTipo == 'MERCHANT'
                  ? 'Esse pedido é entregue pela própria loja — não tem rastreio da ${venda.nomePlataforma}.'
                  : 'Rastreio ainda não disponível — só aparece quando a entrega usa entregador da própria ${venda.nomePlataforma}.',
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  venda.codigoConfirmacaoStatus == 'valido'
                      ? 'Código confirmado ✓'
                      : venda.codigoConfirmacaoStatus == 'invalido'
                          ? (venda.codigoConfirmacaoErro ?? 'Código inválido')
                          : venda.codigoConfirmacaoStatus == 'pendente'
                              ? 'Validando o código com o ${venda.nomePlataforma}…'
                              : 'Confirme direto aqui — sem precisar abrir o link da ${venda.nomePlataforma}.',
                  style: TextStyle(
                    fontSize: 13,
                    color: venda.codigoConfirmacaoStatus == 'valido'
                        ? AppTheme.tomAdaptavel(Colors.green, Theme.of(context).brightness)
                        : venda.codigoConfirmacaoStatus == 'invalido'
                            ? AppTheme.tomAdaptavel(Colors.red, Theme.of(context).brightness)
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              // Sem código salvo: o botão de digitar fica na linha, como antes.
              if (venda.codigoConfirmacaoStatus != 'valido' && !_mostrarCodigoSalvo(venda))
                TextButton(
                  onPressed: _processando ? null : () => _confirmarComCodigo(),
                  child: const Text('Confirmar código'),
                ),
            ],
          ),
          // Código que esse cliente já usou (é o mesmo a cada pedido): um toque,
          // na hora da entrega. Continua conferido pelo marketplace; se o
          // cliente mudou de código, "Digitar outro código" abre o campo.
          if (venda.codigoConfirmacaoStatus != 'valido' && _mostrarCodigoSalvo(venda))
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonal(
                  onPressed: _processando ? null : () => _confirmarComCodigo(codigoPronto: venda.codigoEntregaSalvo),
                  child: Text('Confirmar com ${venda.codigoEntregaSalvo}'),
                ),
                TextButton(
                  onPressed: _processando ? null : () => _confirmarComCodigo(),
                  child: const Text('Digitar outro código'),
                ),
              ],
            ),
          if (venda.codigoRetiradaExibicao != null && venda.codigoRetiradaExibicao!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(Icons.qr_code_2, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  venda.canalVenda == '99food'
                      ? 'Código de entrega (o cliente informa): ${venda.codigoRetiradaExibicao}'
                      : 'Código de retirada: ${venda.codigoRetiradaExibicao}',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Botão de separação — pedido do usuário pra ficar num lugar mais fácil
  /// de achar: estava escondido no fim do card "Acompanhamento iFood", lá
  /// na aba Pagamento, sem nenhuma relação óbvia com pagamento. Vive na aba
  /// Itens agora (topo, antes da lista), que é conceitualmente onde faz
  /// sentido — separar É mexer nos itens do pedido.
  Widget _cardSeparacaoPedido(Venda venda) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (venda.politicaSubstituicao != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Icon(
                      venda.politicaSubstituicao == 'STORE_REMOVE_ITEMS' ? Icons.block : Icons.swap_horiz,
                      size: 16,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        venda.politicaSubstituicao == 'STORE_REMOVE_ITEMS'
                            ? 'Cliente NÃO autoriza substituição — só remover item em falta'
                            : 'Cliente autoriza substituição de item em falta',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    venda.separacaoStatus == 'finalizada'
                        ? 'Separação do pedido finalizada'
                        : venda.separacaoStatus == 'separando'
                            ? 'Separação em andamento'
                            : 'Item faltando na separação (pedido de Mercado)?',
                    style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => SeparacaoPedidoScreen(venda: venda)),
                  ),
                  child: Text(venda.separacaoStatus == null ? 'Separar pedido' : 'Ver separação'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _bannerPagoOnline() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AvisoBanner(
        tipo: TipoAviso.sucesso,
        icone: Icons.check_circle_outline,
        negrito: true,
        texto: 'Já pago online (${_venda.detalheFormaPagamentoOnline ?? _venda.metodoPagamento}) — NÃO cobrar na entrega.',
      ),
    );
  }

  Widget _bannerAguardandoPagamento() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AvisoBanner(
        tipo: TipoAviso.alerta,
        icone: Icons.hourglass_empty,
        negrito: true,
        texto: 'Aguardando confirmação do pagamento online (${_venda.metodoPagamento}) — ainda NÃO cobrar do cliente.',
      ),
    );
  }

  Widget _bannerCancelada() {
    // Distingue de um cancelamento comum (nunca chegou a cobrar nada) —
    // aqui o dinheiro já voltou de verdade pro cliente via Mercado Pago,
    // informação relevante pra qualquer um que abrir essa venda depois,
    // não só pra quem tem permissão de estornar.
    final String texto;
    if (_venda.estornadoOnline) {
      texto = 'VENDA CANCELADA — pagamento estornado em '
          '${DateFormat("dd/MM/yyyy 'às' HH:mm").format(_venda.mercadoPagoEstornadoEm!)}, '
          'dinheiro já devolvido ao cliente pelo Mercado Pago.';
    } else {
      // Pedido explícito do usuário: dizer QUEM cancelou (cliente/loja/
      // sistema, deduzido em Venda.origemCancelamento) e o PORQUÊ, quando
      // disponível — vendas canceladas antes dessa gravação existir (ou
      // com o campo de motivo deixado em branco) caem no fallback
      // "motivo não informado", sem inventar um motivo que não existe.
      final origemLabel = switch (_venda.origemCancelamento) {
        'cliente' => 'pelo cliente',
        'sistema' => 'pelo sistema',
        'marketplace' => _venda.canalVenda == '99food' ? 'pela 99Food' : 'pelo iFood',
        'loja' => 'pela loja',
        _ => '', // marketplace antigo, sem a informação de quem cancelou
      };
      final motivo = _venda.motivoCancelamentoDescricao?.trim();
      final motivoTexto = (motivo != null && motivo.isNotEmpty) ? motivo : 'motivo não informado';
      texto = 'VENDA CANCELADA${origemLabel.isEmpty ? '' : ' $origemLabel'} — $motivoTexto';
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AvisoBanner(
        tipo: TipoAviso.erro,
        icone: Icons.block,
        negrito: true,
        texto: texto,
      ),
    );
  }

  Widget _card({String? titulo, required Widget child}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 6, offset: const Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (titulo != null) ...[
            Text(titulo, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey)),
            const SizedBox(height: 8),
          ],
          child,
        ],
      ),
    );
  }

  /// Antes vinha com cadeado + fundo laranja + `ExpansionTile` (fazia
  /// sentido quando era 1 card colapsado a mais numa lista só com tudo) —
  /// hoje é o conteúdo inteiro da própria aba "Financeiro", que já não
  /// aparece pra quem não tem permissão (vendedor não vê nem a aba). O
  /// cadeado/"informações internas" ficava redundante com isso, dava a
  /// entender que ainda precisava de outra camada de esconderijo. Card
  /// normal agora, mesmo padrão visual do resto da tela.
  /// Pedido de iFood/99Food: conta que FECHA, linha a linha, até o lucro
  /// líquido (12/11 — pedido da Érica: aparecia "Entrega cobrada do cliente
  /// R$12,99" com frete grátis bancado pela loja e o desconto de R$17,99 não
  /// aparecia em lugar nenhum). Mesma fórmula do `calcular_lucro_pedido`:
  /// produtos + entrega − desconto + reembolso − custos/taxas.
  Widget _cardFinanceiroPlataforma(Venda venda, NumberFormat currencyFormat) {
    final brightness = Theme.of(context).brightness;
    final corLaranja = AppTheme.tomAdaptavel(Colors.orange, brightness);
    final corVerde = AppTheme.tomAdaptavel(Colors.green, brightness);
    final plat = venda.nomePlataforma;
    final plataformaEntrega = venda.entregadorTipo != null && venda.entregadorTipo != 'MERCHANT';
    final reembolso = (venda.promocaoReembolsadaIfood ?? 0) + (venda.custoPromocaoExterna ?? 0);
    final freteGratis = (venda.taxaEntregaMarketplace ?? 0) - (venda.taxaEntregaPagaMarketplace ?? venda.taxaEntregaMarketplace ?? 0);
    final descontoLoja = venda.custoPromocaoPropriaIfood ?? (venda.desconto - reembolso).clamp(0, double.infinity).toDouble();
    final cinza = Theme.of(context).colorScheme.onSurfaceVariant;

    Widget nota(String texto) => Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 4),
          child: Text(texto, style: TextStyle(fontSize: 11, color: cinza)),
        );

    final partesDesconto = <String>[
      if (freteGratis > 0.009) 'frete grátis ${currencyFormat.format(freteGratis)}',
      if (venda.desconto - freteGratis > 0.009) 'cupom/promoção ${currencyFormat.format(venda.desconto - freteGratis)}',
    ];
    final quemPagou = <String>[
      if (descontoLoja > 0.009) 'loja ${currencyFormat.format(descontoLoja)}',
      if (reembolso > 0.009) '$plat/parceiro ${currencyFormat.format(reembolso)}',
    ];

    return _card(
      titulo: 'Informações Financeiras',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _linhaValor('Venda dos produtos', venda.subtotal, currencyFormat, cor: corVerde),
          if (venda.valorEntrega > 0)
            plataformaEntrega
                ? nota('Entrega de ${currencyFormat.format(venda.valorEntrega)} fica com a $plat (ela entregou)')
                : _linhaValor('Entrega (taxa do pedido)', venda.valorEntrega, currencyFormat, cor: corVerde),
          if (venda.desconto > 0) ...[
            _linhaValor('Desconto dado ao cliente', -venda.desconto, currencyFormat, cor: corLaranja),
            if (partesDesconto.isNotEmpty) nota('${partesDesconto.join(' + ')}${quemPagou.isNotEmpty ? ' · pago por: ${quemPagou.join(', ')}' : ''}'),
          ],
          if (reembolso > 0) _linhaValor('Reembolso do desconto ($plat/parceiro)', reembolso, currencyFormat, cor: corVerde),
          if ((venda.taxaServicoCliente ?? 0) > 0)
            nota('Taxa de serviço de ${currencyFormat.format(venda.taxaServicoCliente)} paga pelo cliente fica com a $plat (fora da conta)'),
          const Divider(height: 20),
          _linhaValor('Custo dos produtos', -(venda.custoTotal), currencyFormat, cor: corLaranja),
          if (venda.custoEmbalagem != null) _linhaValor('Embalagem', -venda.custoEmbalagem!, currencyFormat, cor: corLaranja),
          if (!plataformaEntrega && venda.custoEntregaReal != null)
            _linhaValor('Entrega própria (custo)', -venda.custoEntregaReal!, currencyFormat, cor: corLaranja),
          if (venda.taxaComissaoMarketplace != null)
            _linhaValor('Comissão $plat', -venda.taxaComissaoMarketplace!, currencyFormat, cor: corLaranja),
          if (venda.taxaGatewayMarketplace != null)
            _linhaValor('Taxa de pagamento $plat', -venda.taxaGatewayMarketplace!, currencyFormat, cor: corLaranja),
          if (venda.taxaMaquininha != null) _linhaValor('Taxa maquininha', -venda.taxaMaquininha!, currencyFormat, cor: corLaranja),
          if (venda.impostoVenda != null) _linhaValor('Imposto sobre a venda', -venda.impostoVenda!, currencyFormat, cor: corLaranja),
          const Divider(height: 20),
          _linhaValor(venda.finalizada && venda.statusPagamento == 'pago' ? 'Lucro líquido real' : 'Lucro líquido (estimado)',
              venda.lucroLiquidoReal, currencyFormat,
              cor: corVerde, destaque: true),
          _linhaValor(
            'Margem líquida real',
            null,
            currencyFormat,
            textoCustomizado: venda.valorTotal > 0
                ? '${(venda.lucroLiquidoReal / venda.valorTotal * 100).toStringAsFixed(1)}%'
                : '-',
            cor: corVerde,
          ),
        ],
      ),
    );
  }

  Widget _cardInterno(Venda venda, NumberFormat currencyFormat) {
    if (venda.ehPlataformaDelivery) return _cardFinanceiroPlataforma(venda, currencyFormat);
    final brightness = Theme.of(context).brightness;
    final corLaranja = AppTheme.tomAdaptavel(Colors.orange, brightness);
    final corVerde = AppTheme.tomAdaptavel(Colors.green, brightness);

    return _card(
      titulo: 'Informações Financeiras',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
            // Uma vez entregue+pago, o servidor já sobrescreve lucroTotal com
            // o lucro líquido completo (ver Venda.lucroLiquidoReal) — o
            // rótulo "(só produto)" só é verdade enquanto o pedido ainda
            // está em andamento, senão mostraria o valor líquido com nome
            // de bruto (mesma confusão que gerou o bug de dupla subtração
            // encontrado 08/09).
            _linhaValor('Custo Total', venda.custoTotal, currencyFormat, cor: corLaranja),
            _linhaValor(
                venda.finalizada && venda.statusPagamento == 'pago' ? 'Lucro Total' : 'Lucro Total (só produto)',
                venda.lucroTotal, currencyFormat, cor: corVerde),
            _linhaValor(
              venda.finalizada && venda.statusPagamento == 'pago' ? 'Margem' : 'Margem (só produto)',
              null,
              currencyFormat,
              textoCustomizado: venda.valorTotal > 0
                  ? '${(venda.lucroTotal / venda.valorTotal * 100).toStringAsFixed(1)}%'
                  : '-',
              cor: corVerde,
            ),
            // "Lucro Total" acima só desconta custo de produto — cada linha
            // abaixo é um custo operacional real que a loja também paga
            // nessa venda especificamente (configurados em Configurações >
            // Custos Operacionais, ou capturados direto da API do gateway/
            // marketplace), só aparecendo quando existir de fato pra essa
            // venda — sem isso "Lucro Total" ficava sistematicamente
            // otimista, escondendo embalagem/entrega/taxas de quem decide
            // preço e promoção.
            if (venda.custoEmbalagem != null ||
                venda.custoEntregaReal != null ||
                venda.taxaMaquininha != null ||
                venda.impostoVenda != null ||
                venda.mercadoPagoTaxa != null ||
                venda.valorEntrega > 0 ||
                (venda.ehPlataformaDelivery && (venda.taxaComissaoMarketplace != null || venda.taxaGatewayMarketplace != null))) ...[
              const Divider(height: 20),
              if (venda.custoEmbalagem != null)
                _linhaValor('Embalagem', -venda.custoEmbalagem!, currencyFormat, cor: corLaranja),
              // Contraparte da linha "Entrega própria" (custo) logo abaixo —
              // sem essa linha, o valor que o cliente pagou de entrega nunca
              // aparecia em lugar nenhum do card Financeiro (só o custo
              // aparecia, subtraindo, dando a impressão de que a receita da
              // entrega tinha sumido — já está contada em `lucroTotal`/
              // `lucro_bruto` via `valor_total`, mas invisível aqui até agora).
              if (venda.valorEntrega > 0)
                _linhaValor('Entrega cobrada do cliente', venda.valorEntrega, currencyFormat, cor: corVerde),
              if (venda.custoEntregaReal != null)
                _linhaValor('Entrega própria (custo)', -venda.custoEntregaReal!, currencyFormat, cor: corLaranja),
              if (venda.taxaMaquininha != null)
                _linhaValor('Taxa maquininha', -venda.taxaMaquininha!, currencyFormat, cor: corLaranja),
              if (venda.impostoVenda != null)
                _linhaValor('Imposto sobre a venda', -venda.impostoVenda!, currencyFormat, cor: corLaranja),
              if (venda.mercadoPagoTaxa != null)
                _linhaValor('Taxa Mercado Pago', -venda.mercadoPagoTaxa!, currencyFormat, cor: corLaranja),
              if (venda.ehPlataformaDelivery && venda.taxaComissaoMarketplace != null)
                _linhaValor('Comissão marketplace', -venda.taxaComissaoMarketplace!, currencyFormat, cor: corLaranja),
              if (venda.ehPlataformaDelivery && venda.taxaGatewayMarketplace != null)
                _linhaValor('Taxa pagamento (marketplace)', -venda.taxaGatewayMarketplace!, currencyFormat,
                    cor: corLaranja),
              // Frete grátis bancado pela PRÓPRIA loja (não o iFood) — já
              // embutido em valorTotal (não entra de novo na conta), só
              // exibido informativamente pra mostrar quanto custou a
              // promoção.
              if (venda.ehPlataformaDelivery &&
                  venda.custoPromocaoPropriaIfood != null &&
                  venda.custoPromocaoPropriaIfood! > 0)
                _linhaValor(
                  venda.freteGratisIfood ? 'Frete grátis (custeado pela loja)' : 'Promoção própria (custeada pela loja)',
                  -venda.custoPromocaoPropriaIfood!,
                  currencyFormat,
                  cor: corLaranja,
                ),
              // Quando o iFood banca parte do desconto dado ao cliente, ele
              // devolve esse valor separado pra loja (lançamento real
              // "Promoção custeada pelo iFood" no Extrato Financeiro) — só
              // aparece quando existir, igual as demais linhas do card.
              if (venda.ehPlataformaDelivery &&
                  venda.promocaoReembolsadaIfood != null &&
                  venda.promocaoReembolsadaIfood! > 0)
                _linhaValor('Reembolso promoção ${venda.nomePlataforma}', venda.promocaoReembolsadaIfood!, currencyFormat,
                    cor: corVerde),
              _linhaValor('Lucro líquido real', venda.lucroLiquidoReal, currencyFormat,
                  cor: corVerde, destaque: true),
              _linhaValor(
                'Margem líquida real',
                null,
                currencyFormat,
                textoCustomizado: venda.valorTotal > 0
                    ? '${(venda.lucroLiquidoReal / venda.valorTotal * 100).toStringAsFixed(1)}%'
                    : '-',
                cor: corVerde,
              ),
            ],
        ],
      ),
    );
  }

  Widget _linhaInfo(IconData icon, String label, String valor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurface),
                children: [
                  TextSpan(text: '$label: ', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  TextSpan(text: valor, style: const TextStyle(fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _linhaComAcao({
    required IconData icon,
    required String label,
    required String valor,
    required IconData iconAcao,
    required Color corAcao,
    required VoidCallback onTap,
    bool ultima = false,
  }) {
    return Padding(
      padding: EdgeInsets.only(top: 6, bottom: ultima ? 0 : 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurface),
                children: [
                  TextSpan(text: '$label: ', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  TextSpan(text: valor, style: const TextStyle(fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(iconAcao, size: 20, color: corAcao),
            ),
          ),
        ],
      ),
    );
  }

  Widget _linhaValor(
    String label,
    double? valor,
    NumberFormat format, {
    Color? cor,
    bool destaque = false,
    String? textoCustomizado,
  }) {
    final texto = textoCustomizado ?? '${valor! < 0 ? '-' : ''}${format.format(valor.abs())}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: destaque ? 16 : 14,
              fontWeight: destaque ? FontWeight.bold : FontWeight.normal,
              color: destaque ? Theme.of(context).colorScheme.onSurface : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            texto,
            style: TextStyle(
              fontSize: destaque ? 17 : 14,
              fontWeight: destaque ? FontWeight.bold : FontWeight.w600,
              color: cor ?? Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  /// Custo/lucro por item mora só na aba Financeiro agora (`_cardLucroPorItem`)
  /// — este card fica só com o que qualquer um precisa pra montar/conferir
  /// o pedido (produto, quantidade, preço, observação do cliente).
  Widget _itemCard(ItemVenda item, NumberFormat currencyFormat) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 4, offset: const Offset(0, 1))],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.produto.nome, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                const SizedBox(height: 2),
                Text(
                  '${item.quantidade}x ${currencyFormat.format(item.precoUnitario)}',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                if (item.observacaoCliente != null && item.observacaoCliente!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '"${item.observacaoCliente}"',
                    style: TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      color: AppTheme.tomAdaptavel(Colors.orange, Theme.of(context).brightness),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(currencyFormat.format(item.precoTotal), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
        ],
      ),
    );
  }
}
