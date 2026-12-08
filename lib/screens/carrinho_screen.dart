import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:gestor/providers/carrinho_provider.dart';
import 'package:gestor/providers/produto_provider.dart';
import 'package:gestor/models/cliente.dart';
import 'package:gestor/models/zona_entrega.dart';
import 'package:gestor/screens/editar_cliente_screen.dart';
import 'package:gestor/screens/opcao_entrega_screen.dart';
import 'package:gestor/screens/pagamento_screen.dart';
import 'package:gestor/widgets/preco_com_desconto.dart';
import 'package:uuid/uuid.dart';

import '../config/supabase_config.dart';
import '../providers/auth_provider.dart';
import '../providers/cliente_provider.dart';
import '../providers/zona_entrega_provider.dart';
import '../repositories/carrinho_cliente_repository.dart';
import '../repositories/cliente_repository.dart';
import '../services/distancia_service.dart';
import '../utils/agendamento_utils.dart';
import '../widgets/enviar_orcamento_dialog.dart';

/// Resolve e já seleciona a zona de entrega do cliente no `CarrinhoProvider`
/// — usa a distância já salva no cadastro dele (mesmo campo que
/// `OpcaoEntregaScreen` usa/alimenta) e, se não tiver, calcula na hora.
/// Necessário sempre que um cliente é selecionado FORA do fluxo normal via
/// `OpcaoEntregaScreen` (que já faz isso sozinho) — sem chamar isso, frete e
/// "falta pro frete grátis" ficam em branco (bug real 10/09, achado ao
/// retomar um carrinho salvo em "Carrinhos do dia").
Future<void> resolverZonaEntregaParaCliente(
  BuildContext context,
  Cliente cliente,
  CarrinhoProvider carrinhoProvider,
) async {
  final zonaProvider = context.read<ZonaEntregaProvider>();
  var distanciaKm = cliente.rangeDistancia;

  if (distanciaKm == null) {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null || cliente.enderecoCompleto.isEmpty) return;
    final enderecoEmpresa = await DistanciaService.buscarEnderecoEmpresa(empresaId);
    if (enderecoEmpresa == null) return;
    final rota = await DistanciaService.calcularRota(
      origem: enderecoEmpresa,
      destino: (cliente.latitude != null && cliente.longitude != null)
          ? '${cliente.latitude},${cliente.longitude}'
          : cliente.enderecoCompleto,
    );
    if (rota == null) return;
    distanciaKm = rota.distanciaKm;
    if (cliente.idCliente != null) {
      unawaited(ClienteRepository().atualizarDistancia(
        cliente.idCliente!,
        rangeDistancia: rota.distanciaKm,
        estimativaEntrega: rota.duracaoMin,
      ));
    }
  }

  await zonaProvider.garantirAtualizadas();
  carrinhoProvider.selecionarZonaEntrega(zonaProvider.zonaParaDistancia(distanciaKm));
}

/// O carrinho guarda uma cópia do cliente de quando ele foi escolhido. Se o
/// cadastro muda depois (endereço editado no carrinho ou na tela de
/// Clientes), a cópia ficava velha: distância e frete de antes (caso real
/// 24/11: 2,9 km no Vender, 8,2 km no cadastro). Troca pela versão da lista
/// de clientes e, se é entrega, refaz a faixa pela distância nova. Devolve
/// um aviso pra mostrar quando a faixa mudou (ou saiu de todas), senão null.
/// Usada pelo Carrinho do celular e pelo Vender do PC — uma regra só.
Future<String?> atualizarClienteDoCarrinho(
  BuildContext context,
  CarrinhoProvider carrinho,
  ClientProvider clientes,
) async {
  final atual = carrinho.clienteSelecionado;
  if (atual?.idCliente == null) return null;
  final novo = clientes.clientes.where((c) => c.idCliente == atual!.idCliente).firstOrNull;
  if (novo == null) return null;
  final mudouEndereco = novo.enderecoExibicao != atual!.enderecoExibicao ||
      novo.rangeDistancia != atual.rangeDistancia ||
      novo.latitude != atual.latitude ||
      novo.longitude != atual.longitude;
  if (!mudouEndereco && novo.nome == atual.nome && novo.saldo == atual.saldo) return null;

  final faixaAntes = carrinho.zonaEntregaSelecionada;
  carrinho.selecionarCliente(novo);
  if (!mudouEndereco || faixaAntes == null) return null;

  // Sem distância nova, a faixa do endereço antigo não pode ficar valendo.
  if (novo.rangeDistancia == null) carrinho.selecionarZonaEntrega(null);
  await resolverZonaEntregaParaCliente(context, novo, carrinho);
  final faixa = carrinho.zonaEntregaSelecionada;
  final km = novo.rangeDistancia?.toStringAsFixed(1).replaceAll('.', ',');
  final kmTexto = km == null ? '' : ' ($km km)';
  if (faixa == null && km == null) {
    return 'Não consegui calcular a distância do endereço novo — abra a Entrega de novo pra tentar outra vez ou digitar os km.';
  }
  // Fora de todas as faixas: não deixa a venda seguir como "retirada" sem
  // ninguém perceber.
  if (faixa == null) return 'Endereço novo$kmTexto fora das faixas de entrega — escolha a entrega de novo.';
  if (faixa.id != faixaAntes.id) return 'Endereço novo$kmTexto: entrega mudou pra ${faixa.nome}.';
  return null;
}

/// Editar o endereço do cliente do carrinho sem sair da venda. O cadastro
/// recalcula a rota ao salvar e atualiza o `ClientProvider`; quem chama
/// escuta o provider e aplica com `atualizarClienteDoCarrinho`.
/// `comoJanela`: no PC abre numa janela por cima da venda.
Future<void> editarEnderecoDoClienteDoCarrinho(BuildContext context, CarrinhoProvider carrinho,
    {bool comoJanela = false}) async {
  final cliente = carrinho.clienteSelecionado;
  if (cliente?.idCliente == null) return;
  final tela = EditarClienteScreen(clienteSelecionado: cliente!);
  if (comoJanela) {
    await showDialog(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(40),
        child: SizedBox(
          width: 760,
          height: (MediaQuery.sizeOf(ctx).height - 80).clamp(400, 860).toDouble(),
          child: tela,
        ),
      ),
    );
  } else {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => tela));
  }
}

/// Abre a tela de Entrega (cliente, zona, retirada, agendamento) e aplica o
/// resultado no carrinho, já mesclando o que o cliente tinha no carrinho
/// compartilhado (WhatsApp/site/orçamento salvo). Usada pelo Carrinho do
/// celular e pelo Vender do PC — uma regra só.
///
/// `comoJanela`: no PC abre por cima da venda, numa janela, em vez de cobrir
/// a tela toda (a venda continua visível atrás).
Future<void> escolherClienteEEntrega(BuildContext context, CarrinhoProvider carrinhoProvider,
    {bool comoJanela = false, Cliente? clienteInicial}) async {
  final tela = OpcaoEntregaScreen(
    subtotal: carrinhoProvider.subtotal,
    clienteInicial: clienteInicial,
    modoInicial: carrinhoProvider.retiradaPosterior ? 'retirada' : 'entrega',
  );
  final resultado = comoJanela
      ? await showDialog(
          context: context,
          builder: (ctx) => Dialog(
            clipBehavior: Clip.antiAlias,
            insetPadding: const EdgeInsets.all(40),
            child: SizedBox(
              width: 760,
              height: (MediaQuery.sizeOf(ctx).height - 80).clamp(400, 860).toDouble(),
              child: tela,
            ),
          ),
        )
      : await Navigator.push(context, MaterialPageRoute(builder: (context) => tela));
  if (resultado == null || resultado is! Map<String, dynamic>) return;
  final Cliente cliente = resultado['cliente'];
  final ZonaEntrega? zona = resultado['zona'];
  final JanelaHorarioAgendamento? agendamento = resultado['agendamento'];
  carrinhoProvider.selecionarCliente(cliente);
  carrinhoProvider.selecionarZonaEntrega(zona);
  carrinhoProvider.selecionarAgendamento(agendamento);
  carrinhoProvider.definirSemEntregaComoBalcao(resultado['balcao'] == true);
  if (cliente.idCliente == null || !context.mounted) return;

  // Se o cliente já tem algo no carrinho compartilhado, mescla com o que
  // está sendo montado — evita ir procurar em "Carrinhos do dia".
  try {
    final carrinhoExistente = await CarrinhoClienteRepository().consultar(cliente.idCliente!);
    if (carrinhoExistente.vazio || !context.mounted) return;
    final catalogo = Provider.of<ProdutoProvider>(context, listen: false).produtos;
    final ignorados = carrinhoProvider.mesclarItensRemotos(catalogo, carrinhoExistente.itens);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(
        ignorados.isEmpty
            ? 'Itens que esse cliente já tinha no carrinho foram adicionados aqui.'
            : 'Itens do carrinho anterior adicionados (${ignorados.length} não puderam ser trazidos: ${ignorados.join(", ")}).',
      )),
    );
  } catch (e) {
    debugPrint('Erro ao carregar carrinho existente do cliente: $e');
  }
}

/// Salva o carrinho ativo no cliente selecionado (mesma tabela do
/// WhatsApp/site) e esvazia o carrinho pra começar outro atendimento.
Future<void> salvarOrcamentoNoCliente(CarrinhoProvider carrinhoProvider) async {
  final cliente = carrinhoProvider.clienteSelecionado;
  if (cliente?.idCliente == null) return;
  final itensPayload =
      carrinhoProvider.itens.map((i) => {'produto_id': i.produto.id, 'quantidade': i.quantidade}).toList();
  await CarrinhoClienteRepository().salvarComoStaff(cliente!.idCliente!, itensPayload);
  carrinhoProvider.limparCarrinho();
}

class CarrinhoScreen extends StatefulWidget {
  final String idVenda;

  const CarrinhoScreen({
    Key? key,
    required this.idVenda,
  }) : super(key: key);

  @override
  State<CarrinhoScreen> createState() => _CarrinhoScreenState();
}

class _CarrinhoScreenState extends State<CarrinhoScreen> {
  late String idVenda;
  double? _valorMinimoPedido;
  bool _salvandoOrcamento = false;
  final TextEditingController _cupomController = TextEditingController();
  late final ClientProvider _clientes;
  bool _sincronizando = false;

  @override
  void dispose() {
    _clientes.removeListener(_sincronizarCliente);
    _cupomController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    idVenda = widget.idVenda.isNotEmpty ? widget.idVenda : const Uuid().v4();
    _carregarValorMinimo();
    _clientes = context.read<ClientProvider>()..addListener(_sincronizarCliente);
    // O cadastro pode ter mudado enquanto o carrinho estava fechado.
    WidgetsBinding.instance.addPostFrameCallback((_) => _sincronizarCliente());
  }

  Future<void> _sincronizarCliente() async {
    if (_sincronizando || !mounted) return;
    _sincronizando = true;
    try {
      final aviso = await atualizarClienteDoCarrinho(context, context.read<CarrinhoProvider>(), _clientes);
      if (aviso != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(aviso)));
      }
    } finally {
      _sincronizando = false;
    }
  }

  Future<void> _carregarValorMinimo() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    try {
      final data = await supabase
          .from('empresas')
          .select('valor_minimo_pedido')
          .eq('id', empresaId)
          .single();
      final valor = (data['valor_minimo_pedido'] as num?)?.toDouble();
      if (mounted) setState(() => _valorMinimoPedido = valor);
    } catch (e) {
      debugPrint('Erro ao carregar valor mínimo de pedido: $e');
    }
  }

  Future<void> selecionarCliente(CarrinhoProvider carrinhoProvider) =>
      escolherClienteEEntrega(context, carrinhoProvider);

  Future<void> _salvarOrcamento(CarrinhoProvider carrinhoProvider) async {
    final cliente = carrinhoProvider.clienteSelecionado;
    if (cliente?.idCliente == null) return;

    setState(() => _salvandoOrcamento = true);
    try {
      await salvarOrcamentoNoCliente(carrinhoProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Orçamento salvo pra ${cliente!.nome} — retome em "Carrinhos do dia".')),
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível salvar: $e')));
    } finally {
      if (mounted) setState(() => _salvandoOrcamento = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final carrinhoProvider = context.watch<CarrinhoProvider>();
    final colorScheme = Theme.of(context).colorScheme;
    final vazio = carrinhoProvider.itens.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Carrinho de Compras'),
        actions: [
          // Salva esse carrinho no cliente selecionado (mesma tabela do
          // WhatsApp/site) e libera o carrinho ativo pra montar outro do
          // zero — pra quando outro cliente precisa de atenção no meio do
          // atendimento (ver [[gestor_multiplos_atendimentos_carrinho]]).
          if (!vazio && carrinhoProvider.clienteSelecionado != null)
            IconButton(
              icon: _salvandoOrcamento
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.save_outlined),
              tooltip: 'Salvar orçamento e começar outro',
              onPressed: _salvandoOrcamento ? null : () => _salvarOrcamento(carrinhoProvider),
            ),
          if (!vazio)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Esvaziar carrinho',
              onPressed: () {
                carrinhoProvider.limparCarrinho();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Carrinho esvaziado!')),
                );
              },
            ),
        ],
      ),
      body: vazio ? _estadoVazio(colorScheme) : _corpo(context, carrinhoProvider, colorScheme),
    );
  }

  Widget _estadoVazio(ColorScheme colorScheme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shopping_bag_outlined, size: 56, color: colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              'Seu carrinho está vazio',
              style: TextStyle(fontWeight: FontWeight.w600, color: colorScheme.onSurface),
            ),
            const SizedBox(height: 4),
            Text(
              'Volte pra tela de venda e adicione produtos.',
              style: TextStyle(color: colorScheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _corpo(BuildContext context, CarrinhoProvider carrinhoProvider, ColorScheme colorScheme) {
    final abaixoDoMinimo =
        _valorMinimoPedido != null && carrinhoProvider.totalCarrinho < _valorMinimoPedido!;
    final podeAvancar = carrinhoProvider.clienteSelecionado != null && !abaixoDoMinimo;

    return Column(
      children: [
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            itemCount: carrinhoProvider.itens.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (ctx, i) {
              final item = carrinhoProvider.itens[i];
              return _itemCard(context, carrinhoProvider, item, colorScheme);
            },
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: colorScheme.surface,
            border: Border(top: BorderSide(color: colorScheme.outlineVariant)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (carrinhoProvider.clienteSelecionado != null)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: Text(carrinhoProvider.clienteSelecionado!.nome),
                      subtitle: Text(
                        [
                          carrinhoProvider.clienteSelecionado!.enderecoExibicao,
                          if (carrinhoProvider.clienteSelecionado!.rangeDistancia != null)
                            '${carrinhoProvider.clienteSelecionado!.rangeDistancia!.toStringAsFixed(1).replaceAll('.', ',')} km',
                        ].where((p) => p.isNotEmpty).join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (carrinhoProvider.clienteSelecionado!.idCliente != null)
                            IconButton(
                              icon: const Icon(Icons.edit_location_alt_outlined),
                              tooltip: 'Editar endereço',
                              onPressed: () => editarEnderecoDoClienteDoCarrinho(context, carrinhoProvider),
                            ),
                          TextButton(
                            onPressed: () => selecionarCliente(carrinhoProvider),
                            child: const Text('Trocar'),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: OutlinedButton.icon(
                      onPressed: () => selecionarCliente(carrinhoProvider),
                      icon: const Icon(Icons.person_add_alt),
                      label: const Text('Selecionar Cliente'),
                    ),
                  ),

                _cupomSection(context, carrinhoProvider),
                const SizedBox(height: 8),

                _linhaResumo(context, 'Subtotal', 'R\$ ${carrinhoProvider.subtotal.toStringAsFixed(2)}'),
                if (carrinhoProvider.desconto > 0)
                  _linhaResumo(
                    context,
                    carrinhoProvider.cupomAplicado != null ? 'Cupom (${carrinhoProvider.cupomAplicado!.codigo})' : 'Desconto',
                    '- R\$ ${carrinhoProvider.desconto.toStringAsFixed(2)}',
                    cor: Colors.green,
                  ),
                // "Entrega" só pode dizer "Frete Grátis" depois de um cliente
                // selecionado — sem cliente, valorEntregaCalculado também dá 0
                // (nada foi calculado ainda), e mostrar "Grátis" nesse ponto
                // já enganou cliente que recebeu print da tela achando que o
                // frete tava confirmado (bug real 10/09).
                _linhaResumo(
                  context,
                  'Entrega',
                  carrinhoProvider.clienteSelecionado == null
                      ? 'A calcular'
                      : (carrinhoProvider.valorEntregaCalculado == 0
                          ? (carrinhoProvider.zonaEntregaSelecionada == null
                              ? (carrinhoProvider.balcao ? 'Balcão (leva agora)' : 'Retirada na loja')
                              : 'Frete Grátis')
                          : 'R\$ ${carrinhoProvider.valorEntregaCalculado.toStringAsFixed(2)}'),
                  cor: carrinhoProvider.clienteSelecionado != null &&
                          carrinhoProvider.zonaEntregaSelecionada != null &&
                          carrinhoProvider.valorEntregaCalculado == 0
                      ? Colors.green
                      : null,
                ),
                if (carrinhoProvider.valorFaltanteParaFreteGratis > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Faltam R\$ ${carrinhoProvider.valorFaltanteParaFreteGratis.toStringAsFixed(2)} para frete grátis',
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ),
                const Divider(height: 20),
                _linhaResumo(
                  context,
                  'Total',
                  'R\$ ${carrinhoProvider.totalCarrinho.toStringAsFixed(2)}',
                  negrito: true,
                  tamanho: 20,
                ),

                if (abaixoDoMinimo)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Pedido mínimo: R\$ ${_valorMinimoPedido!.toStringAsFixed(2)} '
                      '(faltam R\$ ${(_valorMinimoPedido! - carrinhoProvider.totalCarrinho).toStringAsFixed(2)})',
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                      textAlign: TextAlign.center,
                    ),
                  ),

                const SizedBox(height: 12),
                // 25/11: também sem cliente (só a imagem, pra mandar pelo celular)
                if (carrinhoProvider.itens.isNotEmpty) ...[
                  OutlinedButton(
                    onPressed: () => mostrarEnviarOrcamento(context, carrinhoProvider),
                    child: Text(carrinhoProvider.clienteSelecionado != null
                        ? 'Enviar orçamento no WhatsApp'
                        : 'Orçamento em imagem'),
                  ),
                  const SizedBox(height: 8),
                ],
                ElevatedButton(
                  onPressed: !podeAvancar
                      ? null
                      : () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => PagamentoScreen(
                                idVenda: idVenda,
                                valorTotal: carrinhoProvider.totalCarrinho,
                                carrinho: carrinhoProvider.itens.map((item) => item.toMap()).toList(),
                                cliente: carrinhoProvider.clienteSelecionado!,
                                desconto: carrinhoProvider.desconto,
                                cupomId: carrinhoProvider.cupomAplicado?.id,
                                valorEntrega: carrinhoProvider.valorEntregaCalculado,
                                entregaSelecionada: carrinhoProvider.entregaSelecionadaId,
                                zonaEntrega: carrinhoProvider.zonaEntregaSelecionada,
                                agendamento: carrinhoProvider.agendamentoSelecionado,
                              ),
                            ),
                          );
                        },
                  style: ElevatedButton.styleFrom(minimumSize: const Size(double.infinity, 52)),
                  child: Text(
                    '${carrinhoProvider.totalUnidades} ite${carrinhoProvider.totalUnidades == 1 ? 'm' : 'ns'} — '
                    'Ir para pagamento',
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _itemCard(
    BuildContext context,
    CarrinhoProvider carrinhoProvider,
    ItemCarrinho item,
    ColorScheme colorScheme,
  ) {
    final produto = item.produto;
    final quantidade = item.quantidade;
    final imagemUrl = produto.imagemUrl.isNotEmpty
        ? produto.imagemUrlExibicao
        : 'http://imagens.lukz.com.br/produtos/${produto.codigoBarras}.png';

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 48,
                height: 48,
                child: CachedNetworkImage(
                  imageUrl: imagemUrl,
                  fit: BoxFit.cover,
                  errorWidget: (context, url, error) => Container(
                    color: colorScheme.surfaceContainerHighest,
                    child: Icon(Icons.image_not_supported_outlined, size: 20, color: colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(produto.nome, maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  PrecoComDesconto(produto: produto),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.remove),
                    onPressed: () => carrinhoProvider.atualizarQuantidadeProduto(produto.id!, quantidade - 1),
                  ),
                  Text(quantidade.toString(), style: const TextStyle(fontWeight: FontWeight.bold)),
                  IconButton(
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.add),
                    onPressed: () => carrinhoProvider.atualizarQuantidadeProduto(produto.id!, quantidade + 1),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Remover',
              onPressed: () => carrinhoProvider.removerProduto(produto.id!),
            ),
          ],
        ),
      ),
    );
  }

  Widget _linhaResumo(BuildContext context, String rotulo, String valor, {Color? cor, bool negrito = false, double tamanho = 15}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(rotulo, style: TextStyle(fontSize: tamanho, fontWeight: negrito ? FontWeight.bold : FontWeight.w500)),
          Text(
            valor,
            style: TextStyle(fontSize: tamanho, fontWeight: negrito ? FontWeight.bold : FontWeight.normal, color: cor),
          ),
        ],
      ),
    );
  }

  Widget _cupomSection(BuildContext context, CarrinhoProvider carrinhoProvider) {
    final cupom = carrinhoProvider.cupomAplicado;

    if (cupom != null) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.green.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.green.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            const Icon(Icons.local_offer, color: Colors.green, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '"${cupom.codigo}" aplicado',
                style: const TextStyle(fontWeight: FontWeight.w600, color: Colors.green),
              ),
            ),
            TextButton(
              onPressed: carrinhoProvider.removerCupom,
              child: const Text('Remover'),
            ),
          ],
        ),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _cupomController,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Cupom de desconto',
                  isDense: true,
                ),
              ),
              if (carrinhoProvider.erroCupom != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    carrinhoProvider.erroCupom!,
                    style: const TextStyle(color: Colors.red, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: OutlinedButton(
            onPressed: carrinhoProvider.validandoCupom
                ? null
                : () {
                    final empresaId = context.read<AuthProvider>().empresaId;
                    if (empresaId == null) return;
                    carrinhoProvider.aplicarCupom(empresaId, _cupomController.text);
                  },
            child: Text(carrinhoProvider.validandoCupom ? '...' : 'Aplicar'),
          ),
        ),
      ],
    );
  }
}
