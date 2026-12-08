import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/supabase_config.dart';
import '../models/cliente.dart';
import '../models/zona_entrega.dart';
import '../providers/auth_provider.dart';
import '../providers/cliente_provider.dart';
import '../providers/zona_entrega_provider.dart';
import '../repositories/conversa_whatsapp_repository.dart';
import '../repositories/cliente_repository.dart';
import '../services/distancia_service.dart';
import '../utils/agendamento_utils.dart';
import '../utils/busca_utils.dart';
import '../utils/cliente_validators.dart';
import 'adicionar_cliente_screen.dart';
import 'configuracao_entrega_screen.dart';
import 'editar_cliente_screen.dart';

/// Escolhe o cliente da venda e resolve a entrega: usa a distância já
/// calculada e salva no cadastro do cliente (ver `DistanciaService`) pra
/// achar a zona de entrega correspondente em `ZonaEntregaProvider`. Se o
/// cliente ainda não tem distância salva, calcula na hora.
class OpcaoEntregaScreen extends StatefulWidget {
  final double subtotal;

  /// Já abre com este cliente escolhido (ex: "Nova venda" na ficha do cliente).
  final Cliente? clienteInicial;

  /// 'entrega' (padrão), 'retirada' ou 'balcao' — abre já na modalidade que
  /// a venda tem (ex: "Agendar" no PC com a venda marcada como retirada).
  final String modoInicial;

  const OpcaoEntregaScreen(
      {super.key, required this.subtotal, this.clienteInicial, this.modoInicial = 'entrega'});

  @override
  State<OpcaoEntregaScreen> createState() => _OpcaoEntregaScreenState();
}

class _OpcaoEntregaScreenState extends State<OpcaoEntregaScreen> {
  final _buscaClienteController = TextEditingController();

  Cliente? _clienteSelecionado;
  List<Cliente> _clientesFiltrados = [];
  bool _carregandoClientes = true;

  // Busca com ~6 mil clientes (29/11): normalizar (acento/minúscula) a lista
  // inteira a cada tecla e desenhar centenas de resultados travava a tela.
  // Texto normalizado fica pronto por lista carregada; a busca espera uma
  // pausa curta na digitação; a tela mostra no máximo [_maxResultados].
  static const _maxResultados = 30;
  Timer? _debounceBusca;
  List<Cliente>? _indiceDe;
  List<String> _indiceTexto = const [];
  List<Cliente>? _indiceKyteDe;
  List<String> _indiceKyteTexto = const [];

  /// Última mensagem no WhatsApp por cliente (últimos 3 dias). A lista sem busca
  /// mostra primeiro quem está conversando agora — antes eram só os últimos
  /// cadastrados, e cliente antigo falando no WhatsApp não aparecia (Lucas, 25/11).
  Map<String, DateTime> _ultimaConversa = {};

  // Cadastros "consultivos" do histórico do Kyte (sem login, ficam fora da
  // lista normal — ver [[gestor_vinculo_cliente_cross_canal]]) só aparecem
  // aqui quando a busca acha um, com atalho pra promover na hora sem sair
  // do fluxo de venda pra achar de novo em Clientes > Histórico Kyte.
  List<Cliente> _todosClientesKyte = [];
  List<Cliente> _clientesKyteFiltrados = [];
  String? _promovendoKyteId;

  // 'entrega' | 'retirada' (vem buscar depois, passa pela Fila) | 'balcao'
  // (leva na hora, nasce entregue).
  late String _modo = widget.modoInicial;
  bool get _retirarNaLoja => _modo != 'entrega';
  double? _distanciaKm;
  int? _estimativaMin;
  bool _calculandoDistancia = false;
  FalhaRota? _falhaRota;

  /// Km digitado pelo vendedor quando a rota não saiu. Só escolhe a faixa
  /// desta venda: não vai pro cadastro, senão a rota de verdade nunca mais
  /// seria calculada pra esse cliente.
  bool _distanciaDigitada = false;
  final _kmController = TextEditingController();
  ZonaEntrega? _zonaEncontrada;

  Map<String, dynamic>? _horarioFuncionamento;
  bool _agendando = false;
  OpcaoDataAgendamento? _dataEscolhida;
  JanelaHorarioAgendamento? _janelaEscolhida;

  @override
  void initState() {
    super.initState();
    _carregarClientes();
    _carregarHorarioFuncionamento();
  }

  Future<void> _carregarHorarioFuncionamento() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    try {
      final data = await supabase
          .from('empresas')
          .select('horario_funcionamento')
          .eq('id', empresaId)
          .single();
      if (mounted) {
        setState(() {
          _horarioFuncionamento = data['horario_funcionamento'] as Map<String, dynamic>?;
          final opcoes = gerarOpcoesData(_horarioFuncionamento);
          _dataEscolhida = opcoes.isNotEmpty ? opcoes.first : null;
        });
      }
    } catch (e) {
      debugPrint('Erro ao carregar horário de funcionamento: $e');
    }
  }

  @override
  void dispose() {
    _debounceBusca?.cancel();
    _buscaClienteController.dispose();
    _kmController.dispose();
    super.dispose();
  }

  Future<void> _carregarClientes() async {
    final conversas = ConversaWhatsappRepository().listarRecentes(dias: 3).catchError((Object e) {
      debugPrint('Erro ao buscar conversas recentes do WhatsApp: $e');
      return <ConversaWhatsappResumo>[];
    });
    final clientesProvider = Provider.of<ClientProvider>(context, listen: false);
    final kyte = await ClienteRepository().listarHistoricoKyte();
    await clientesProvider.carregarClientes();
    final recentes = await conversas;
    if (!mounted) return;
    setState(() {
      _todosClientesKyte = kyte;
      _ultimaConversa = {
        for (final c in recentes.reversed)
          if (c.clienteId != null) c.clienteId!: c.ultimaEm,
      };
      _carregandoClientes = false;
    });
    // Quem digitou antes da lista terminar de carregar via só o cadastro
    // antigo do Kyte (o cliente de verdade não aparecia, risco de criar
    // duplicado): refaz a busca com a lista completa.
    final textoDigitado = _buscaClienteController.text;
    if (textoDigitado.trim().isNotEmpty) {
      _filtrarClientes(textoDigitado, Provider.of<ClientProvider>(context, listen: false).clientes);
    }

    final provider = Provider.of<ClientProvider>(context, listen: false);
    final inicial = widget.clienteInicial;
    // Versão recém-carregada do cliente (endereço/distância podem ter mudado).
    final clienteJaSelecionado = inicial == null
        ? provider.clienteSelecionado
        : provider.clientes.where((c) => c.idCliente == inicial.idCliente).firstOrNull ?? inicial;
    if (clienteJaSelecionado != null) {
      _selecionarCliente(clienteJaSelecionado);
    }
  }

  void _filtrarClientes(String texto, List<Cliente> todosClientes) {
    if (!identical(_indiceDe, todosClientes)) {
      _indiceDe = todosClientes;
      _indiceTexto = [
        for (final c in todosClientes) normalizarBusca([c.nome, c.celular, c.enderecoCompleto].join(' ')),
      ];
    }
    if (!identical(_indiceKyteDe, _todosClientesKyte)) {
      _indiceKyteDe = _todosClientesKyte;
      _indiceKyteTexto = [
        for (final c in _todosClientesKyte) normalizarBusca([c.nome, c.telefoneKyte ?? ''].join(' ')),
      ];
    }
    final termo = normalizarBusca(texto).trim();
    final palavras = termo.isEmpty ? const <String>[] : termo.split(RegExp(r'\s+'));
    bool bate(String alvo) => palavras.every(alvo.contains);
    // Busca vazia = volta pros recentes. Antes devolvia a lista inteira e,
    // ao apagar o texto, a tela tentava desenhar os ~6 mil de uma vez.
    final filtrados = palavras.isEmpty ? <Cliente>[] : <Cliente>[
      for (var i = 0; i < todosClientes.length; i++)
        if (bate(_indiceTexto[i])) todosClientes[i],
    ];
    final kyteEncontrados = palavras.isEmpty
        ? <Cliente>[]
        : <Cliente>[
            for (var i = 0; i < _todosClientesKyte.length; i++)
              if (bate(_indiceKyteTexto[i])) _todosClientesKyte[i],
          ];
    // Kyte já vinculado (pessoa_id) = o cliente tem cadastro de verdade, só
    // que com outro nome (ex.: "Mariana Meira Rabello" no Kyte, "Mariana" no
    // site — achado real 29/11). Mostra o cadastro principal na lista normal
    // em vez do Kyte, que dava "já está vinculado a outra conta" ao usar.
    final idsFiltrados = filtrados.map((c) => c.idCliente).toSet();
    for (final k in kyteEncontrados.where((k) => k.pessoaId != null)) {
      final principal = todosClientes.where((c) => c.idCliente == k.pessoaId).firstOrNull;
      if (principal != null && idsFiltrados.add(principal.idCliente)) {
        filtrados.add(principal);
      }
    }
    // Quem já comprou primeiro (mais recente no topo); sem compra, fica na
    // ordem alfabética depois. Com o limite de 30 na tela, cliente de verdade
    // não pode ficar atrás de contato que nunca pediu.
    final semCompra = DateTime(0);
    final ordemOriginal = {for (var i = 0; i < filtrados.length; i++) filtrados[i].idCliente: i};
    filtrados.sort((a, b) {
      final porCompra = (b.ultimaCompra ?? semCompra).compareTo(a.ultimaCompra ?? semCompra);
      return porCompra != 0 ? porCompra : ordemOriginal[a.idCliente]!.compareTo(ordemOriginal[b.idCliente]!);
    });
    setState(() {
      _clientesFiltrados = filtrados;
      _clientesKyteFiltrados = kyteEncontrados.where((k) => k.pessoaId == null).toList();
    });
  }

  /// Promove o cadastro Kyte na hora (mesma RPC de `cliente_detalhes_screen`,
  /// ver [[gestor_vinculo_cliente_cross_canal]]) e já seleciona pra essa
  /// venda — evita sair da tela de entrega pra ir em Clientes > Histórico
  /// Kyte e voltar depois.
  Future<void> _usarCadastroKyte(Cliente cliente) async {
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Usar este cadastro'),
        content: Text(
          'O telefone ${cliente.telefoneKyte ?? ''} vira o telefone oficial desse cadastro e ele passa a '
          'fazer parte da lista normal de clientes. O histórico de pedidos continua o mesmo.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirmar')),
        ],
      ),
    );
    if (confirmou != true || !mounted) return;

    setState(() => _promovendoKyteId = cliente.idCliente);
    try {
      await ClienteRepository().promoverHistoricoKyte(cliente.idCliente!);
      // Relê do banco — nunca cair de volta no objeto `cliente` do histórico
      // Kyte (telefone placeholder + canal_origem kyte_historico): editar em
      // cima dele desfazia a promoção (achado real 26/09).
      final promovido = await ClienteRepository().buscarPorId(cliente.idCliente!);
      if (promovido == null) throw Exception('cadastro não encontrado depois de liberar');
      await _carregarClientes();
      if (!mounted) return;
      setState(() {
        _buscaClienteController.clear();
        _clientesFiltrados = [];
        _clientesKyteFiltrados = [];
      });
      await _selecionarCliente(promovido);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cadastro liberado — cliente selecionado pra essa venda.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível usar esse cadastro: $e')),
      );
    } finally {
      if (mounted) setState(() => _promovendoKyteId = null);
    }
  }

  Future<void> _selecionarCliente(Cliente cliente) async {
    _debounceBusca?.cancel();
    setState(() {
      _clienteSelecionado = cliente;
      _buscaClienteController.text = cliente.nome;
      _clientesFiltrados = [];
      _distanciaKm = cliente.rangeDistancia;
      _estimativaMin = cliente.estimativaEntrega;
      _zonaEncontrada = null;
      _falhaRota = null;
      _distanciaDigitada = false;
      _calculandoDistancia = false;
      _kmController.clear();
    });

    if (_distanciaKm == null) {
      await _calcularDistanciaAgora(cliente);
    } else {
      _resolverZona();
    }
  }

  /// Cliente ainda não tem distância salva (cadastro antigo, ou geocoding
  /// falhou na hora de salvar) — calcula agora em vez de travar a venda.
  Future<void> _calcularDistanciaAgora(Cliente cliente) async {
    final empresaId = context.read<AuthProvider>().empresaId;
    final enderecoCliente = cliente.enderecoCompleto;
    if (empresaId == null || enderecoCliente.isEmpty) return;

    setState(() {
      _calculandoDistancia = true;
      _falhaRota = null;
    });
    FalhaRota? falha;
    final enderecoEmpresa = await DistanciaService.buscarEnderecoEmpresa(empresaId);
    if (enderecoEmpresa == null) {
      falha = FalhaRota.semEnderecoLoja;
    } else {
      final rota = await DistanciaService.calcularRota(
        origem: enderecoEmpresa,
        destino: (cliente.latitude != null && cliente.longitude != null)
            ? '${cliente.latitude},${cliente.longitude}'
            : enderecoCliente,
        aoFalhar: (f) => falha = f,
      );
      // Trocou de cliente enquanto o Google respondia: a distância é do outro.
      if (!mounted || _clienteSelecionado?.idCliente != cliente.idCliente) return;
      if (rota != null) {
        setState(() {
          _distanciaKm = rota.distanciaKm;
          _estimativaMin = rota.duracaoMin;
          // Atualiza o cliente em memória também — sem isso, quem confirma
          // a entrega logo em seguida ainda carregava a versão antiga (sem
          // distância) pro resto do checkout.
          if (_clienteSelecionado?.idCliente == cliente.idCliente) {
            _clienteSelecionado = _clienteSelecionado!.copyWith(
              rangeDistancia: rota.distanciaKm,
              estimativaEntrega: rota.duracaoMin,
            );
          }
        });
        // Salva no cadastro do cliente pra não precisar recalcular (chamada
        // paga à API) no próximo checkout — best-effort, não trava a venda
        // se falhar.
        if (cliente.idCliente != null) {
          unawaited(
            ClienteRepository().atualizarDistancia(
              cliente.idCliente!,
              rangeDistancia: rota.distanciaKm,
              estimativaEntrega: rota.duracaoMin,
            ),
          );
        }
      }
    }
    if (!mounted || _clienteSelecionado?.idCliente != cliente.idCliente) return;
    setState(() {
      _calculandoDistancia = false;
      _falhaRota = falha;
    });
    _resolverZona();
  }

  void _usarKmDigitado() {
    final km = ClienteValidators.parseNumero(_kmController.text);
    if (km == null || !km.isFinite || km <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Digite a distância em km, por exemplo 3,5.')),
      );
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _distanciaKm = km;
      _estimativaMin = null;
      _distanciaDigitada = true;
    });
    _resolverZona();
  }

  void _desfazerKmDigitado() => setState(() {
        _distanciaKm = null;
        _zonaEncontrada = null;
        _distanciaDigitada = false;
      });

  Future<void> _editarEnderecoClienteSelecionado() async {
    final cliente = _clienteSelecionado;
    if (cliente == null) return;
    final salvou = await Navigator.push<Cliente>(
      context,
      MaterialPageRoute(builder: (_) => EditarClienteScreen(clienteSelecionado: cliente)),
    );
    if (!mounted || salvou == null) return; // voltou sem salvar
    // Relê do banco (EditarClienteScreen já recalculou e salvou distância).
    // Antes procurava numa lista em memória com fallback silencioso pro
    // `cliente` antigo — a edição salvava no banco mas a venda continuava
    // mostrando o cadastro velho (bug recorrente, 26/09).
    try {
      final atualizado = await ClienteRepository().buscarPorId(cliente.idCliente!);
      if (!mounted) return;
      if (atualizado == null) throw Exception('cadastro não encontrado');
      await _selecionarCliente(atualizado);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Salvo, mas não consegui recarregar o cliente: $e')),
      );
    }
  }

  Future<void> _resolverZona() async {
    if (_distanciaKm == null) return;
    final provider = context.read<ZonaEntregaProvider>();
    await provider.garantirAtualizadas();
    if (!mounted || _distanciaKm == null) return;
    final zona = provider.zonaParaDistancia(_distanciaKm!);
    setState(() => _zonaEncontrada = zona);
  }

  void _abrirRotaNoGoogleMaps() async {
    if (_clienteSelecionado == null) return;
    // Sem origin, o Google Maps usa a localização atual de quem abriu o
    // link — não a loja — e mostra uma rota totalmente diferente da que o
    // app calculou (achado real 12/09: usuário testando de outro lugar via
    // o botão viu 4,4km/11min, enquanto o cálculo real loja→cliente,
    // conferido direto na API, dava 6,1km/11min corretamente).
    final empresaId = context.read<AuthProvider>().empresaId;
    final enderecoEmpresa = empresaId != null ? await DistanciaService.buscarEnderecoEmpresa(empresaId) : null;
    final destino = Uri.encodeComponent(_clienteSelecionado!.enderecoCompleto);
    final origemParam = enderecoEmpresa != null ? '&origin=${Uri.encodeComponent(enderecoEmpresa)}' : '';
    final url = 'https://www.google.com/maps/dir/?api=1$origemParam&destination=$destino&travelmode=driving';
    if (!mounted) return;
    if (await canLaunchUrl(Uri.parse(url))) {
      await launchUrl(Uri.parse(url));
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Não foi possível abrir o Google Maps')),
      );
    }
  }

  bool get _podeConfirmar {
    if (_clienteSelecionado == null) return false;
    if (_modo != 'balcao' && _agendando && _janelaEscolhida == null) return false;
    if (_retirarNaLoja) return true;
    return _zonaEncontrada != null;
  }

  void _confirmar() {
    if (!_podeConfirmar) return;
    Navigator.pop(context, {
      'cliente': _clienteSelecionado,
      'zona': _retirarNaLoja ? null : _zonaEncontrada,
      'agendamento': _modo != 'balcao' && _agendando ? _janelaEscolhida : null,
      'balcao': _modo == 'balcao',
    });
  }

  @override
  Widget build(BuildContext context) {
    final clienteProvider = context.watch<ClientProvider>();
    final todosClientes = clienteProvider.clientes;
    // A lista geral vem em ordem alfabética (certo pra buscar por nome). Sem
    // busca, mostra os mais recentes: quem falou no WhatsApp por último, quem
    // comprou por último, ou quem foi cadastrado nas últimas 24 h (acabou de
    // criar o cliente durante a venda). Cadastro mais velho não conta: o lote
    // de 5.454 contatos sem pedido criado em 27/11 tomava todos os lugares.
    final limiteCadastro = DateTime.now().subtract(const Duration(hours: 24));
    DateTime recencia(Cliente c) {
      var r = DateTime(0);
      for (final d in [
        _ultimaConversa[c.idCliente],
        c.ultimaCompra,
        if (c.dataCadastro != null && c.dataCadastro!.isAfter(limiteCadastro)) c.dataCadastro,
      ]) {
        if (d != null && d.isAfter(r)) r = d;
      }
      return r;
    }

    final mostrandoRecentes = _buscaClienteController.text.isEmpty && _clientesFiltrados.isEmpty;
    final clientesParaMostrar = mostrandoRecentes
        ? ([
            for (final c in todosClientes)
              // números do simulador de testes da atendente (55219000000xx) não entram na lista rápida
              if (!c.celular.replaceAll(RegExp(r'\D'), '').contains('219000000')) (c, recencia(c)),
          ]..sort((a, b) => b.$2.compareTo(a.$2)))
            .take(8)
            .map((e) => e.$1)
            .toList()
        : _clientesFiltrados.take(_maxResultados).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Entrega'),
        actions: [
          // Atalho pra configuração de zonas/preço de entrega — pulava o
          // menu Configurações (já restrito a dono/gerente) inteiro, então
          // vendedor conseguia mexer em preço de frete por aqui.
          if (context.watch<AuthProvider>().podeVerFinancas)
            IconButton(
              icon: const Icon(Icons.settings),
              tooltip: 'Configurar zonas de entrega',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ConfiguracaoEntregaScreen()),
              ),
            ),
        ],
      ),
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _buscaClienteController,
                // No PC (janela do Vender) já abre pronto pra digitar; no
                // celular não, pra não subir o teclado por cima da tela.
                autofocus: MediaQuery.sizeOf(context).width >= 1200,
                decoration: const InputDecoration(
                  labelText: 'Buscar cliente (nome, celular ou endereço)',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (texto) {
                  setState(() {});
                  _debounceBusca?.cancel();
                  _debounceBusca = Timer(const Duration(milliseconds: 200), () {
                    if (mounted) _filtrarClientes(texto, context.read<ClientProvider>().clientes);
                  });
                },
              ),
              const SizedBox(height: 8),

              if (_carregandoClientes)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                )
              else
                ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: clientesParaMostrar.length,
                  itemBuilder: (context, index) {
                    final cliente = clientesParaMostrar[index];
                    return ListTile(
                      title: Text(cliente.nome),
                      subtitle: Text(cliente.enderecoCompleto.isNotEmpty
                          ? cliente.enderecoExibicao
                          : cliente.celular),
                      // Balão = falou no WhatsApp nos últimos 3 dias
                      trailing: Icon(_ultimaConversa.containsKey(cliente.idCliente)
                          ? Icons.chat_bubble_outline
                          : Icons.person),
                      selected: _clienteSelecionado?.idCliente == cliente.idCliente,
                      onTap: () => _selecionarCliente(cliente),
                    );
                  },
                ),
              if (!mostrandoRecentes && _clientesFiltrados.length > _maxResultados)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    'Mostrando $_maxResultados de ${_clientesFiltrados.length} — digite mais (sobrenome, telefone ou rua).',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),

              if (_clientesKyteFiltrados.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Text(
                    'Encontrado no histórico Kyte (sem cadastro ativo)',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
                ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _clientesKyteFiltrados.length,
                  itemBuilder: (context, index) {
                    final cliente = _clientesKyteFiltrados[index];
                    return ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(cliente.nome),
                      subtitle: Text(cliente.telefoneKyte ?? ''),
                      trailing: _promovendoKyteId == cliente.idCliente
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : TextButton(
                              onPressed: () => _usarCadastroKyte(cliente),
                              child: const Text('Usar este cadastro'),
                            ),
                    );
                  },
                ),
              ],

              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  icon: const Icon(Icons.person_add),
                  label: const Text('Cadastrar novo cliente'),
                  onPressed: () async {
                    // Antes só recarregava a lista e deixava a pessoa achar
                    // o cliente recém-criado na mão (lista é alfabética,
                    // então ele quase nunca aparecia nos 5 primeiros) —
                    // agora seleciona direto, sem precisar procurar.
                    final novoCliente = await Navigator.push<Cliente>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => AdicionarClienteScreen(),
                      ),
                    );
                    await _carregarClientes();
                    if (novoCliente != null && mounted) {
                      _selecionarCliente(novoCliente);
                    }
                  },
                ),
              ),

              if (_clienteSelecionado != null) ...[
                const Divider(),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'entrega', label: Text('Entrega'), icon: Icon(Icons.delivery_dining)),
                      ButtonSegment(value: 'retirada', label: Text('Retirada'), icon: Icon(Icons.storefront)),
                      ButtonSegment(value: 'balcao', label: Text('Balcão'), icon: Icon(Icons.point_of_sale)),
                    ],
                    selected: {_modo},
                    showSelectedIcon: false,
                    onSelectionChanged: (s) => setState(() => _modo = s.first),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    switch (_modo) {
                      'retirada' => 'Cliente vem buscar depois — entra na Fila pra separar.',
                      'balcao' => 'Cliente está na loja e leva na hora — venda já sai concluída.',
                      _ => 'Levamos até o cliente.',
                    },
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
                if (!_retirarNaLoja) _buildResumoEntrega(),
                if (_modo != 'balcao') ...[
                  const Divider(),
                  _buildAgendamento(),
                ],
              ],

              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _podeConfirmar ? _confirmar : null,
                  child: const Text('Confirmar Entrega'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// "Quero agora" (padrão) vs "Agendar" — mesmas janelas de 1h dentro do
  /// horário de funcionamento oferecidas no checkout do site, pro vendedor
  /// marcar hora quando o cliente pede por telefone/WhatsApp. Vale tanto
  /// pra entrega quanto pra retirada.
  Widget _buildAgendamento() {
    final opcoesData = gerarOpcoesData(_horarioFuncionamento);
    if (opcoesData.isEmpty) return const SizedBox.shrink();

    final janelasHorario = _dataEscolhida != null
        ? gerarJanelasHorario(_dataEscolhida!.data, _dataEscolhida!.diaSemana, _horarioFuncionamento)
        : <JanelaHorarioAgendamento>[];

    // Mesma faixa configurada na zona que vira a previsão automática
    // (ConclusaoVendaScreen) quando o vendedor não agenda — mostrada aqui
    // como legenda de "Quero agora", igual ao checkout do site.
    final estimativaMin = _zonaEncontrada?.estimativaMinMin;
    final estimativaMax = _zonaEncontrada?.estimativaMinMax;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('Quando?', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ChoiceChip(
                    label: const Text('Quero agora'),
                    selected: !_agendando,
                    onSelected: (_) => setState(() {
                      _agendando = false;
                      _janelaEscolhida = null;
                    }),
                  ),
                  if (_modo == 'entrega' && estimativaMin != null && estimativaMax != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 4),
                      child: Text(
                        'Entrega estimada em $estimativaMin–$estimativaMax min',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ChoiceChip(
                label: const Text('Agendar'),
                selected: _agendando,
                onSelected: (_) => setState(() => _agendando = true),
              ),
            ),
          ],
        ),
        if (_agendando) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: opcoesData.map((opcao) {
              return ChoiceChip(
                label: Text(opcao.label),
                selected: _dataEscolhida?.data == opcao.data,
                onSelected: (_) => setState(() {
                  _dataEscolhida = opcao;
                  _janelaEscolhida = null;
                }),
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
          if (janelasHorario.isEmpty)
            Text(
              'Sem horários disponíveis nesse dia.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: janelasHorario.map((janela) {
                return ChoiceChip(
                  label: Text(janela.label),
                  selected: _janelaEscolhida?.inicio == janela.inicio,
                  onSelected: (_) => setState(() => _janelaEscolhida = janela),
                );
              }).toList(),
            ),
        ],
      ],
    );
  }

  Widget _buildResumoEntrega() {
    if (_calculandoDistancia) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Row(
          children: [
            SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Text('Calculando distância...'),
          ],
        ),
      );
    }

    if (_distanciaKm == null) {
      // O cliente CONTINUA selecionado aqui — só falta endereço válido pra
      // calcular a distância (comum em cadastro promovido do histórico
      // Kyte, que às vezes só tem nome+telefone, sem endereço nenhum).
      // Sem essa deixa clara, dava a impressão de que o cadastro "sumiu" e
      // levava a criar um duplicado — achado real 12/09 (Vanessa Souza:
      // pedido de R$119,90 foi parar num cadastro novo, separado dos 10
      // pedidos antigos dela, até eu mesclar de volta manualmente).
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              switch (_falhaRota) {
                FalhaRota.googleIndisponivel =>
                  'O Google Maps não respondeu agora. O endereço de "${_clienteSelecionado?.nome}" está salvo, '
                      'não precisa digitar de novo. Tente outra vez ou digite os km.',
                FalhaRota.semEnderecoLoja =>
                  'Não consegui ler o endereço da loja pra calcular a distância. Confira a internet e o endereço '
                      'em Dados da Loja, ou digite os km.',
                _ => 'Não foi possível calcular a distância até "${_clienteSelecionado?.nome}". '
                    'O cadastro continua selecionado — só falta um endereço válido.',
              },
              style: TextStyle(color: Colors.red[700]),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_falhaRota != null && _falhaRota != FalhaRota.enderecoNaoEncontrado)
                  FilledButton.icon(
                    icon: const Icon(Icons.refresh),
                    label: const Text('Tentar de novo'),
                    onPressed: () => _calcularDistanciaAgora(_clienteSelecionado!),
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.edit_location_alt_outlined),
                  label: Text(_falhaRota == null || _falhaRota == FalhaRota.enderecoNaoEncontrado
                      ? 'Completar endereço do cliente'
                      : 'Ver endereço do cliente'),
                  onPressed: _editarEnderecoClienteSelecionado,
                ),
              ],
            ),
            // Sem endereço nenhum não há o que entregar: primeiro completa o cadastro.
            if (_falhaRota != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    width: 140,
                    child: TextField(
                      controller: _kmController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Distância', suffixText: 'km', isDense: true),
                      onSubmitted: (_) => _usarKmDigitado(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(onPressed: _usarKmDigitado, child: const Text('Usar')),
                ],
              ),
            ],
          ],
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Distância: ${_distanciaKm!.toStringAsFixed(1)} km'),
            if (_distanciaDigitada)
              Row(
                children: [
                  const Expanded(child: Text('Digitada por você, vale só nesta venda.')),
                  TextButton(onPressed: _desfazerKmDigitado, child: const Text('Corrigir')),
                ],
              ),
            if (_estimativaMin != null) Text('Tempo estimado: $_estimativaMin min'),
            TextButton.icon(
              onPressed: _abrirRotaNoGoogleMaps,
              icon: const Icon(Icons.map),
              label: const Text('Ver rota no Google Maps'),
            ),
            const Divider(),
            if (_zonaEncontrada == null)
              Text(
                'Nenhuma zona de entrega cadastrada cobre essa distância. '
                'Cadastre uma em Configurações > Opções de Entrega.',
                style: TextStyle(color: Colors.red[700]),
              )
            else ...[
              Text(
                'Zona: ${_zonaEncontrada!.nome}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Builder(builder: (context) {
                final freteGratis = _zonaEncontrada!.valorMinimoFreteGratis != null &&
                    widget.subtotal >= _zonaEncontrada!.valorMinimoFreteGratis!;
                return Text(
                  freteGratis
                      ? 'Frete grátis!'
                      : 'Valor da entrega: R\$ ${_zonaEncontrada!.valor.toStringAsFixed(2)}',
                  style: TextStyle(
                    color: freteGratis ? Colors.green : null,
                    fontWeight: FontWeight.bold,
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}
