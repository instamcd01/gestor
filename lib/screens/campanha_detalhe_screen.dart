import 'package:excel/excel.dart' hide TextSpan;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/campanha_ativacao.dart';
import '../config/supabase_config.dart';
import '../providers/auth_provider.dart';
import '../providers/branding_provider.dart';
import '../repositories/campanha_ativacao_repository.dart';
import '../utils/planilha_utils.dart';
import '../utils/produto_validators.dart';
import '../utils/copiar_imagem.dart';
import '../utils/telefone_utils.dart';
import '../widgets/aviso_banner.dart';
import '../widgets/estado_erro_lista.dart';
import 'filtro_clientes_campanha_screen.dart';

String _formatarReais(double valor) => 'R\$ ${ProdutoValidators.formatarMoeda(valor)}';

/// Só pra exibição na lista — recebe o formato "com DDI" que o resto do
/// app usa internamente (ver normalizarTelefoneParaAuth) e devolve algo
/// legível tipo "+55 (21) 97150-9079".
String _formatarTelefoneExibicao(String digitos) {
  if (digitos.length < 12) return digitos;
  final ddi = digitos.substring(0, 2);
  final ddd = digitos.substring(2, 4);
  final resto = digitos.substring(4);
  if (resto.length == 9) return '+$ddi ($ddd) ${resto.substring(0, 5)}-${resto.substring(5)}';
  if (resto.length == 8) return '+$ddi ($ddd) ${resto.substring(0, 4)}-${resto.substring(4)}';
  return '+$ddi $ddd $resto';
}

/// Cada informação opcional que pode aparecer no card de contato — visível
/// por padrão (comportamento atual), o usuário desmarca o que não quer ver.
/// Nome, chip de perfil e checkbox "Enviei" ficam sempre no card: são o
/// mínimo pra identificar e operar a lista, não fazem sentido esconder.
enum CampoCartaoContato {
  telefone('Telefone e origem'),
  valorReferencia('Valor gasto no histórico'),
  notaInterna('Nota interna (produto/ciclo)'),
  pedidosNaCampanha('Pedidos e valor desde que entrou na campanha'),
  status('Status de ativação'),
  compras('Compras (total e último pedido)'),
  pets('Pets'),
  contatoRecente('Contato recente (WhatsApp e outras campanhas)');

  final String rotulo;
  const CampoCartaoContato(this.rotulo);
}

const _chaveCamposCartaoContato = 'campanha_campos_cartao_contato';
// Campos criados em 18/12 (compras, pets, contato recente): entram ligados
// uma vez também pra quem já tinha personalizado o card.
const _chaveCamposNovos1812 = 'campanha_campos_cartao_novos_1812';
const _camposNovos1812 = [CampoCartaoContato.compras, CampoCartaoContato.pets, CampoCartaoContato.contatoRecente];
// "Esconder enviados" lembrado neste aparelho, pra qualquer campanha — antes
// voltava desligado toda vez que a tela abria (reclamação do usuário 09/10).
const _chaveEsconderEnviados = 'campanha_esconder_enviados';

const _aliasesContatos = {
  'telefone': ['telefone', 'celular', 'whatsapp', 'contato', 'fone', 'número', 'numero'],
  'nome': ['nome', 'nome no whatsapp', 'contato salvo como'],
  'origem': ['origem', 'plataforma', 'fonte'],
};

class CampanhaDetalheScreen extends StatefulWidget {
  final CampanhaAtivacao campanha;
  const CampanhaDetalheScreen({super.key, required this.campanha});

  @override
  State<CampanhaDetalheScreen> createState() => _CampanhaDetalheScreenState();
}

class _CampanhaDetalheScreenState extends State<CampanhaDetalheScreen> {
  bool _processando = false;
  late Future<MetricasCampanha> _futuroMetricas;
  late Future<List<ContatoCampanha>> _futuroContatos;

  // Mensagem única, editada uma vez só — ao selecionar um contato na lista
  // ela é reescrita com o nome+perfil dele (opcional: o usuário pode apagar
  // o nome se estiver salvo errado). Pedido do usuário: mais fácil ajustar
  // o texto de uma vez do que editar campo por campo em 269 contatos.
  final _mensagemController = TextEditingController();
  String? _contatoSelecionadoId;
  bool _primeiraSelecaoFeita = false;
  bool _esconderEnviados = false;

  // Corpo de mensagem salvo pelo usuário como padrão da campanha (sem a
  // saudação — essa continua gerada por contato). Carregado uma vez do
  // `widget.campanha` recebido e atualizado localmente ao salvar; sobrevive
  // a qualquer pull-to-refresh (que não reseta esse campo) e a reabrir a
  // tela (vem do banco de novo via `widget.campanha.mensagemPadrao`).
  String? _mensagemPadraoAtual;

  // Cópia mutável da lista resolvida pelo FutureBuilder — necessária pra que
  // marcar "já enviei" num contato atualize o contador/filtro na hora, sem
  // esperar um pull-to-refresh (o Future em si só resolve uma vez).
  List<ContatoCampanha>? _contatosCache;

  // Quais campos opcionais aparecem no card de cada contato — preferência
  // salva neste aparelho (SharedPreferences), vale pra qualquer campanha,
  // não é um dado da campanha em si. Começa com tudo visível (igual ao
  // comportamento antes dessa tela existir) até carregar o que foi salvo.
  Set<CampoCartaoContato> _camposCartao = CampoCartaoContato.values.toSet();
  Map<String, DetalhesContatoCampanha> _detalhes = const {};

  late bool _envioAutomatico = widget.campanha.envioAutomatico;
  bool _salvandoEnvioAutomatico = false;

  // Envio pelo WhatsApp oficial (configurável por campanha, 05/12). Cópia
  // local porque `widget.campanha` é imutável e a config muda nesta tela.
  late String? _modelo = widget.campanha.modeloWhatsapp;
  late String? _modeloImagemUrl = widget.campanha.modeloImagemUrl;
  late List<String> _modeloVariaveis = widget.campanha.modeloVariaveis;
  late String? _modeloTexto = widget.campanha.modeloTexto;
  Future<({int aptos, int aguardando, int enviadosOficial})>? _futuroPreviaOficial;
  bool _liberandoOficial = false;

  Future<void> _alterarEnvioAutomatico(bool ligado) async {
    setState(() => _salvandoEnvioAutomatico = true);
    try {
      await CampanhaAtivacaoRepository().definirEnvioAutomatico(widget.campanha.id, ligado);
      if (mounted) setState(() => _envioAutomatico = ligado);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não deu pra salvar: $e')));
      }
    } finally {
      if (mounted) setState(() => _salvandoEnvioAutomatico = false);
    }
  }

  /// Botão do envio automático. Só liga com modelo aprovado na Meta; o envio
  /// manual (lista abaixo) segue funcionando de qualquer jeito.
  Widget _cartaoEnvioAutomatico() {
    final semModelo = _modelo == null;
    final atraso = widget.campanha.envioAtrasoMinutos;
    final quando = atraso < 60 ? '$atraso min' : '${(atraso / 60).toStringAsFixed(atraso % 60 == 0 ? 0 : 1)} h';
    return Card(
      child: SwitchListTile(
        title: const Text('Envio automático'),
        subtitle: Text(semModelo
            ? 'Indisponível: falta um modelo de mensagem aprovado pela Meta. O envio manual continua normal.'
            : _envioAutomatico
                ? (widget.campanha.origemSistema == 'carrinho_abandonado'
                    ? 'Ligado: manda sozinho $quando depois que o cliente para de mexer no carrinho, a qualquer hora. Você ainda pode mandar à mão.'
                    : 'Ligado: manda sozinho $quando depois que o contato entra na lista, das 8h às 20h. Você ainda pode mandar à mão.')
                : 'Desligado: só envio manual.'),
        value: _envioAutomatico,
        onChanged: (semModelo || _salvandoEnvioAutomatico || widget.campanha.arquivada)
            ? null
            : _alterarEnvioAutomatico,
      ),
    );
  }

  static const _rotulosVariaveis = {
    'nome': 'Nome do cliente',
    'produto_ultimo_pedido': 'Produto do último pedido (com estoque)',
    'loja': 'Nome da loja',
  };

  /// Cartão do envio pelo número oficial da loja: o modelo aprovado na Meta
  /// sai com imagem, texto e botões, sem abrir conversa por conversa.
  Widget _cartaoWhatsappOficial() {
    final arquivada = widget.campanha.arquivada;
    final previaImagem = _modeloImagemUrl?.replaceAll('{nome}', 'Maria');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.verified_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text('WhatsApp oficial', style: Theme.of(context).textTheme.titleMedium)),
                TextButton.icon(
                  onPressed: arquivada ? null : _abrirConfigWhatsappOficial,
                  icon: const Icon(Icons.settings_outlined, size: 18),
                  label: const Text('Configurar'),
                ),
              ],
            ),
            Text(
              _modelo == null
                  ? 'Configure um modelo aprovado pela Meta pra mandar pelo número oficial da loja, com imagem e botões.'
                  : 'Modelo: $_modelo · {{n}}: ${_modeloVariaveis.map((v) => _rotulosVariaveis[v] ?? v).join(', ')}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (previaImagem != null) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(
                  previaImagem,
                  height: 140,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Text('Não deu pra carregar a prévia da imagem.'),
                ),
              ),
            ],
            const SizedBox(height: 8),
            FutureBuilder<({int aptos, int aguardando, int enviadosOficial})>(
              future: _futuroPreviaOficial,
              builder: (context, snap) {
                final p = snap.data;
                final aptos = p?.aptos ?? 0;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (snap.hasError)
                      Text('Não deu pra contar os contatos: ${snap.error}', style: const TextStyle(color: Colors.red))
                    else if (p != null)
                      Text('$aptos podem receber agora · ${p.aguardando} na fila de envio · ${p.enviadosOficial} já receberam pelo oficial'),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: (_modelo == null || arquivada || _liberandoOficial || aptos == 0)
                          ? null
                          : () => _enviarWhatsappOficial(aptos),
                      icon: _liberandoOficial
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.send),
                      label: const Text('Enviar pelo WhatsApp oficial'),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _enviarWhatsappOficial(int aptos) async {
    final qtdController = TextEditingController(text: '${aptos < 30 ? aptos : 30}');
    var controlePct = 20;
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Enviar pelo WhatsApp oficial'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Sai pelo número oficial da loja o modelo "$_modelo", com imagem e botões. '
                    'Vai pros próximos contatos da lista (melhores primeiro), das 8h às 20h. '
                    'Fora desse horário fica na fila até as 8h.'),
                const SizedBox(height: 16),
                TextField(
                  controller: qtdController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: 'Quantos contatos agora (de $aptos)', border: const OutlineInputBorder()),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: controlePct,
                  decoration: const InputDecoration(labelText: 'Grupo de controle', border: OutlineInputBorder()),
                  items: const [0, 10, 20, 30]
                      .map((v) => DropdownMenuItem(value: v, child: Text(v == 0 ? 'Sem grupo de controle' : '$v% não recebem (pra medir)')))
                      .toList(),
                  onChanged: (v) => setD(() => controlePct = v ?? 20),
                ),
                const SizedBox(height: 8),
                Text(
                  'O grupo de controle não recebe nada: comparando as compras dele com as de quem recebeu, '
                  'dá pra saber quanto a mensagem vendeu de verdade.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar')),
          ],
        ),
      ),
    );
    final qtd = int.tryParse(qtdController.text.trim()) ?? 0;
    qtdController.dispose();
    if (confirmado != true || qtd <= 0 || !mounted) return;
    setState(() => _liberandoOficial = true);
    try {
      final r = await CampanhaAtivacaoRepository()
          .liberarEnvioOficial(widget.campanha.id, qtd: qtd, controlePct: controlePct);
      if (!mounted) return;
      final partes = [
        '${r.liberados} na fila de envio',
        if (r.controle > 0) '${r.controle} no grupo de controle',
        if (r.semProduto > 0) '${r.semProduto} sem o produto em estoque (ficaram de fora)',
        '${r.restantes} ainda podem receber',
      ];
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(partes.join(' · ')), duration: const Duration(seconds: 6)));
      await _recarregar();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não deu pra enviar: $e')));
      }
    } finally {
      if (mounted) setState(() => _liberandoOficial = false);
    }
  }

  Future<void> _abrirConfigWhatsappOficial() async {
    final modeloCtrl = TextEditingController(text: _modelo ?? '');
    final imagemCtrl = TextEditingController(text: _modeloImagemUrl ?? '');
    final textoCtrl = TextEditingController(text: _modeloTexto ?? '');
    final vars = List<String?>.generate(3, (i) => i < _modeloVariaveis.length ? _modeloVariaveis[i] : null);
    final salvar = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Configurar WhatsApp oficial'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: modeloCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Nome do modelo aprovado na Meta',
                      hintText: 'ex.: natal_estoque_v2',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: imagemCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Imagem do topo (endereço https, opcional)',
                      helperText: 'Use {nome} pra escrever o nome do cliente na imagem. Só se o modelo tiver imagem no topo.',
                      helperMaxLines: 2,
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (var i = 0; i < 3; i++) ...[
                    DropdownButtonFormField<String?>(
                      initialValue: vars[i],
                      decoration: InputDecoration(labelText: 'Variável {{${i + 1}}} do modelo', border: const OutlineInputBorder()),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Nenhuma')),
                        ..._rotulosVariaveis.entries.map((e) => DropdownMenuItem<String?>(value: e.key, child: Text(e.value))),
                      ],
                      onChanged: (v) => setD(() => vars[i] = v),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Text(
                    'Com "Produto do último pedido", quem não tem esse produto em estoque fica de fora.',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: textoCtrl,
                    minLines: 3,
                    maxLines: 8,
                    decoration: const InputDecoration(
                      labelText: 'Texto do modelo (fica na conversa pra atendente)',
                      helperText: 'Aceita {nome}, {produto} e {loja}.',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Salvar')),
          ],
        ),
      ),
    );
    final modelo = modeloCtrl.text.trim();
    final imagem = imagemCtrl.text.trim();
    final texto = textoCtrl.text.trim();
    modeloCtrl.dispose();
    imagemCtrl.dispose();
    textoCtrl.dispose();
    if (salvar != true || !mounted) return;
    if (imagem.isNotEmpty && !imagem.startsWith('https://')) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A imagem precisa ser um endereço https://')));
      return;
    }
    // variáveis em ordem, sem buraco ({{1}} vazio e {{2}} preenchido não existe no modelo)
    final variaveis = vars.whereType<String>().toList();
    try {
      await CampanhaAtivacaoRepository().salvarConfigWhatsappOficial(
        campanhaId: widget.campanha.id,
        modelo: modelo.isEmpty ? null : modelo,
        imagemUrl: imagem.isEmpty ? null : imagem,
        variaveis: variaveis,
        texto: texto.isEmpty ? null : texto,
      );
      if (!mounted) return;
      setState(() {
        _modelo = modelo.isEmpty ? null : modelo;
        _modeloImagemUrl = imagem.isEmpty ? null : imagem;
        _modeloVariaveis = variaveis;
        _modeloTexto = texto.isEmpty ? null : texto;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Configuração salva')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não deu pra salvar: $e')));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _mensagemPadraoAtual = widget.campanha.mensagemPadrao;
    _carregarSiteLoja();
    _carregar();
    _carregarCamposCartao();
    _carregarEsconderEnviados();
  }

  /// Domínio do site da loja pros textos sugeridos — null (sem site
  /// próprio) usa a versão das mensagens que não cita link.
  String? _siteLoja;

  Future<void> _carregarSiteLoja() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    try {
      final data = await supabase.from('empresas').select('dominio_customizado').eq('id', empresaId).maybeSingle();
      final dominio = (data?['dominio_customizado'] as String?)?.trim();
      if (!mounted || dominio == null || dominio.isEmpty) return;
      // O 1º contato pode ter sido selecionado antes do domínio chegar (as
      // duas buscas correm juntas) — aí a mensagem saiu sem os links. Gera
      // de novo só se o texto ainda é a sugestão intocada, pra não apagar
      // edição de quem já começou a mexer.
      ContatoCampanha? selecionado;
      for (final c in _contatosCache ?? const <ContatoCampanha>[]) {
        if (c.contatoId == _contatoSelecionadoId) selecionado = c;
      }
      final sugestaoSemSite = selecionado == null
          ? null
          : _textoInicial(
              nome: selecionado.nomeCliente ?? selecionado.nomeWhatsapp,
              perfil: selecionado.perfil,
              produtosPendentes: selecionado.produtosPendentes,
              produtosLinks: selecionado.produtosLinks,
            );
      setState(() => _siteLoja = dominio);
      if (selecionado != null && _mensagemController.text == sugestaoSemSite) {
        _restaurarSugestaoPadrao(selecionado);
      }
    } catch (e) {
      debugPrint('Erro ao carregar site da loja: $e');
    }
  }

  Future<void> _carregarEsconderEnviados() async {
    final prefs = await SharedPreferences.getInstance();
    final salvo = prefs.getBool(_chaveEsconderEnviados);
    if (salvo == null || !mounted) return;
    setState(() => _esconderEnviados = salvo);
  }

  Future<void> _alterarEsconderEnviados(bool valor) async {
    setState(() => _esconderEnviados = valor);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_chaveEsconderEnviados, valor);
  }

  Future<void> _carregarCamposCartao() async {
    final prefs = await SharedPreferences.getInstance();
    final salvos = prefs.getStringList(_chaveCamposCartaoContato);
    if (salvos == null || !mounted) return;
    final campos = <CampoCartaoContato>{};
    for (final nome in salvos) {
      try {
        campos.add(CampoCartaoContato.values.byName(nome));
      } catch (_) {
        // Nome salvo de uma versão antiga do enum (campo removido/renomeado)
        // — ignora em vez de quebrar o carregamento dos outros.
      }
    }
    if (prefs.getBool(_chaveCamposNovos1812) != true) {
      campos.addAll(_camposNovos1812);
      await prefs.setStringList(_chaveCamposCartaoContato, campos.map((c) => c.name).toList());
      await prefs.setBool(_chaveCamposNovos1812, true);
      if (!mounted) return;
    }
    setState(() => _camposCartao = campos);
  }

  Future<void> _abrirConfigCartao() async {
    var selecao = Set<CampoCartaoContato>.from(_camposCartao);
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Personalizar card do contato'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: CampoCartaoContato.values
                  .map((campo) => CheckboxListTile(
                        value: selecao.contains(campo),
                        title: Text(campo.rotulo),
                        contentPadding: EdgeInsets.zero,
                        onChanged: (v) => setDialogState(() {
                          if (v == true) {
                            selecao.add(campo);
                          } else {
                            selecao.remove(campo);
                          }
                        }),
                      ))
                  .toList(),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Salvar')),
          ],
        ),
      ),
    );
    if (confirmado != true || !mounted) return;

    setState(() => _camposCartao = selecao);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_chaveCamposCartaoContato, selecao.map((c) => c.name).toList());
  }

  @override
  void dispose() {
    _mensagemController.dispose();
    super.dispose();
  }

  void _carregar() {
    _futuroMetricas = CampanhaAtivacaoRepository().obterMetricas(widget.campanha.id);
    _futuroContatos = CampanhaAtivacaoRepository().listarContatos(widget.campanha.id);
    _futuroPreviaOficial = CampanhaAtivacaoRepository().previaEnvioOficial(widget.campanha.id);
    _contatosCache = null;
    _primeiraSelecaoFeita = false;
    _carregarDetalhes();
  }

  /// Compras/pets/contato recente — completa os cards quando chega; se der
  /// erro, os cards ficam só com o básico (a lista não depende disso).
  Future<void> _carregarDetalhes() async {
    try {
      final d = await CampanhaAtivacaoRepository().detalhesContatos(widget.campanha.id);
      if (mounted) setState(() => _detalhes = d);
    } catch (e) {
      debugPrint('campanha_contatos_detalhes: $e');
    }
  }

  Future<void> _marcarEnviado(ContatoCampanha c, bool enviado) async {
    await CampanhaAtivacaoRepository().marcarEnviado(c.contatoId, enviado);
    if (!mounted || _contatosCache == null) return;
    setState(() {
      final idx = _contatosCache!.indexWhere((x) => x.contatoId == c.contatoId);
      if (idx != -1) {
        _contatosCache![idx] = c.copyWith(enviadoEm: enviado ? DateTime.now() : null, limparEnviadoEm: !enviado);
      }
    });
  }

  Future<void> _recarregar() async {
    setState(_carregar);
    await Future.wait([_futuroMetricas, _futuroContatos]);
  }

  /// Campanhas onde a mensagem cita produto(s) específicos do contato —
  /// nelas NUNCA dá pra reaproveitar o texto de um contato pro outro (cada
  /// um tem produto diferente), e "salvar como padrão" fica desabilitado
  /// (achado real 12/09: usuário salvou como padrão com um contato
  /// selecionado e todo mundo passou a ver o produto DAQUELE contato).
  bool get _personalizaPorProduto =>
      widget.campanha.origemSistema == 'prontos_recompra' ||
      widget.campanha.origemSistema == 'segunda_chance_recompra' ||
      widget.campanha.origemSistema == 'reativacao_brinde' ||
      _modeloVariaveis.contains('produto_ultimo_pedido');

  /// Troca de contato: se ainda não tem nada digitado, usa a sugestão
  /// completa (com o tom certo pro perfil). Se já tem um texto (editado ou
  /// não) E a campanha não é personalizada por produto, só troca o nome na
  /// saudação inicial e preserva o resto — pedido do usuário: editar o
  /// corpo da mensagem uma vez e não perder o ajuste ao navegar entre
  /// contatos, só o nome deve mudar sozinho. Em campanha personalizada por
  /// produto isso não se aplica: cada contato SEMPRE gera de novo com o(s)
  /// produto(s) certo(s) dele, nunca preserva o texto do contato anterior.
  void _selecionarContato(ContatoCampanha c) {
    setState(() {
      _contatoSelecionadoId = c.contatoId;
      final nome = c.nomeCliente ?? c.nomeWhatsapp;
      final textoAtual = _mensagemController.text;
      if (textoAtual.trim().isEmpty || _personalizaPorProduto) {
        _mensagemController.text = _textoInicial(
          nome: nome,
          perfil: c.perfil,
          produtosPendentes: c.produtosPendentes,
          produtosLinks: c.produtosLinks,
        );
        return;
      }
      final novaSaudacao = _saudacao(nome);
      if (_regexSaudacao.hasMatch(textoAtual)) {
        _mensagemController.text = textoAtual.replaceFirst(_regexSaudacao, novaSaudacao);
      }
      // Se não achar a saudação no início (usuário apagou/reescreveu), não
      // mexe em nada — respeita a edição de quem tirou a saudação de propósito.
    });
  }

  /// Abre a lista de contatos por trás de um card de métrica (ex: "Ativaram",
  /// "Carrinho abandonado") — mesmo padrão de bottom sheet já usado em
  /// `HistoricoReconciliacaoScreen._abrirLista`. Filtra `_contatosCache` em
  /// memória (já carregado pra montar a lista principal da tela, não busca
  /// de novo no servidor). Tocar num contato da lista seleciona ele no
  /// painel de mensagem e fecha o sheet — mesmo fluxo de tocar direto no
  /// card do contato na lista de baixo.
  void _abrirListaMetrica({
    required String titulo,
    required bool Function(ContatoCampanha) filtro,
    required String Function(ContatoCampanha) subtitulo,
  }) {
    final todos = _contatosCache;
    if (todos == null) return;
    final itens = todos.where(filtro).toList();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        expand: false,
        builder: (ctx, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('$titulo (${itens.length})', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            ),
            const Divider(height: 1),
            Expanded(
              child: itens.isEmpty
                  ? const Center(child: Text('Nenhum contato nessa categoria.'))
                  : ListView.separated(
                      controller: scrollController,
                      itemCount: itens.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final c = itens[index];
                        return ListTile(
                          title: Text(c.nomeCliente ?? c.nomeWhatsapp ?? c.telefone),
                          subtitle: Text(subtitulo(c)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            Navigator.pop(ctx);
                            _selecionarContato(c);
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// Descarta o texto atual e volta pra sugestão padrão do contato
  /// selecionado — pra quando o usuário quer "recomeçar" com o texto padrão
  /// (o salvo pra essa campanha, ou o sugerido por perfil se nada foi salvo
  /// ainda) em vez de manter o texto customizado anterior.
  void _restaurarSugestaoPadrao(ContatoCampanha c) {
    setState(() {
      _mensagemController.text = _textoInicial(
        nome: c.nomeCliente ?? c.nomeWhatsapp,
        perfil: c.perfil,
        produtosPendentes: c.produtosPendentes,
        produtosLinks: c.produtosLinks,
      );
    });
  }

  /// Salva o texto atual (sem a saudação "Oi, Nome!", que continua gerada
  /// por contato) como o padrão dessa campanha — persistido no banco, então
  /// sobrevive a reabrir a tela/atualizar, diferente do rascunho em memória
  /// que se perdia até aqui. Substitui a sugestão fixa por perfil
  /// (vip/inativo/genérico) até alguém apagar esse padrão salvo.
  ///
  /// Em campanha personalizada por produto (achado real 12/09: salvar o
  /// texto puro travava o produto do contato selecionado pra todo mundo),
  /// procura a frase de produtos DESSE contato dentro do texto editado e
  /// troca por `{produtos}` antes de salvar — assim o padrão salvo continua
  /// citando o produto certo de cada cliente, igual a saudação já faz com
  /// o nome. Se o usuário reescreveu/apagou a menção aos produtos, não tem
  /// o que trocar: avisa que esse padrão vai sair igual pra todo mundo.
  Future<void> _salvarComoPadrao(ContatoCampanha? contatoAtual) async {
    final texto = _mensagemController.text.trim();
    if (texto.isEmpty) return;
    var corpo = texto.replaceFirst(_regexSaudacao, '').trim();
    // Links do site são montados na hora pra cada contato (ver
    // [_blocoLinksSite]) — salvar junto travaria os produtos desse contato
    // no padrão de todo mundo.
    final inicioLinks = corpo.indexOf(_marcadorLinksSite);
    if (inicioLinks >= 0) corpo = corpo.substring(0, inicioLinks).trimRight();

    var semProdutoDetectado = false;
    if (_personalizaPorProduto) {
      final produtos = contatoAtual?.produtosPendentes ?? const [];
      if (produtos.isNotEmpty) {
        final frase = _fraseProdutos(produtos);
        if (corpo.contains(frase)) {
          corpo = corpo.replaceFirst(frase, '{produtos}');
        } else if (!corpo.contains(RegExp(r'\{produtos?\}'))) {
          semProdutoDetectado = true;
        }
      }
    }

    try {
      await CampanhaAtivacaoRepository().salvarMensagemPadrao(widget.campanha.id, corpo);
      if (!mounted) return;
      setState(() => _mensagemPadraoAtual = corpo);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          semProdutoDetectado
              ? 'Salvo, mas sem citar produto (não achei a menção original no texto) — vai sair igual pra todo mundo.'
              : 'Mensagem salva como padrão dessa campanha.',
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível salvar: $e')));
    }
  }

  /// Texto inicial pra um contato sem rascunho ainda: usa o padrão salvo
  /// pra essa campanha (`_mensagemPadraoAtual`) se existir, senão cai na
  /// sugestão fixa por perfil (ou, na campanha "Prontos pra recompra"/
  /// "Segunda Chance", na sugestão citando os produtos vencidos desse
  /// contato). Num padrão salvo de campanha personalizada por produto, o
  /// token `{produtos}` (se presente) é trocado pelos produtos DESSE
  /// contato — mesma ideia da saudação com o nome, só que pro produto.
  /// Nessas campanhas o fim da mensagem ganha o link de cada produto no
  /// site (quando a loja tem site), pra quem preferir pedir por lá.
  String _textoInicial({
    required String? nome,
    required String? perfil,
    List<String> produtosPendentes = const [],
    List<ProdutoLinkCampanha> produtosLinks = const [],
  }) {
    final loja = context.read<BrandingProvider>().nomeEmpresa;
    final site = _siteLoja;
    final padrao = _mensagemPadraoAtual;
    final porProduto = _personalizaPorProduto && produtosPendentes.isNotEmpty;
    final links = porProduto ? _blocoLinksSite(site, produtosLinks) : '';
    if (padrao != null && padrao.trim().isNotEmpty) {
      // `{produto}` é o nome usado no texto do WhatsApp oficial; aqui vale igual.
      final corpo = porProduto
          ? padrao.replaceAll(RegExp(r'\{produtos?\}'), _fraseProdutos(produtosPendentes))
          : padrao;
      return '${_saudacao(nome)} $corpo$links';
    }
    if (widget.campanha.origemSistema == 'reativacao_brinde' && produtosPendentes.isNotEmpty) {
      return _mensagemReativacaoBrinde(nome: nome, produtosBrinde: produtosPendentes, site: site);
    }
    if (porProduto) {
      return '${_mensagemProntosRecompra(nome: nome, produtos: produtosPendentes)}$links';
    }
    return _mensagemPadrao(nome: nome, perfil: perfil, loja: loja, site: site);
  }

  Future<void> _abrirWhatsApp(String telefone) async {
    if (_mensagemController.text.contains(RegExp(r'\{(produtos?|nome|loja)\}'))) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('A mensagem ainda tem um campo entre chaves, como {produto}. Troque pelo texto certo antes de enviar.'),
      ));
      return;
    }
    final texto = Uri.encodeComponent(_mensagemController.text);
    // Sem normalizar, um telefone salvo sem o "55" (comum em contato vindo
    // do job de carrinho abandonado, que grava `clientes.telefone` cru) vira
    // link inválido — achado real revisando envio 11/09: DDD 74 aparecia
    // como "número não cadastrado" no WhatsApp por causa disso.
    final telefoneNormalizado = telefoneParaLinkWhatsApp(telefone);
    // `wa.me` passa por um resolvedor de link antes de abrir o WhatsApp de
    // verdade, e esse resolvedor tem um bug conhecido com emoji fora do
    // plano básico (🐾🐶🐱 — os que essa campanha usa) que chegam como "?"
    // do outro lado. `whatsapp://send` abre o app direto, sem esse passo
    // intermediário — tenta esse primeiro, cai pro `wa.me` só se o
    // WhatsApp não estiver instalado (esquema `whatsapp://` não resolve
    // nesse caso).
    // Campanha com imagem no envio manual (17/12): copia a imagem antes de abrir
    // o WhatsApp; na conversa é só Ctrl+V (a imagem leva o texto como legenda).
    final imagem = widget.campanha.imagemManualUrl;
    if (imagem != null && imagem.isNotEmpty) {
      final copiou = await copiarImagemParaAreaDeTransferencia(imagem);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(copiou
              ? 'Imagem copiada! Na conversa, aperte Ctrl+V antes de enviar o texto.'
              : 'Esta campanha tem imagem: anexe a imagem na conversa antes de enviar o texto.'),
        ));
      }
    }
    final uriApp = Uri.parse('whatsapp://send?phone=$telefoneNormalizado&text=$texto');
    final uriWeb = Uri.parse('https://wa.me/$telefoneNormalizado?text=$texto');
    if (await canLaunchUrl(uriApp)) {
      await launchUrl(uriApp, mode: LaunchMode.externalApplication);
    } else if (await canLaunchUrl(uriWeb)) {
      // Sem isso, em alguns aparelhos o link abre numa webview dentro do
      // próprio Gestor em vez de abrir o WhatsApp de verdade.
      await launchUrl(uriWeb, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Não foi possível abrir o WhatsApp.')));
    }
  }

  Future<void> _importarContatos() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'xls'],
      withData: true,
    );
    if (result == null || !mounted) return;

    setState(() => _processando = true);
    try {
      final bytesArquivo = result.files.single.bytes;
      if (bytesArquivo == null) throw StateError('Não foi possível ler o arquivo selecionado.');
      final excel = Excel.decodeBytes(corrigirNumFmtsInvalidos(bytesArquivo));

      Sheet? aba;
      MapaColunasPlanilha? mapa;
      for (final entry in excel.tables.entries) {
        if (entry.value.rows.isEmpty) continue;
        final m = MapaColunasPlanilha.deCabecalho(entry.value.rows.first, _aliasesContatos);
        if (m.indicePorCampo['telefone'] != null) {
          aba = entry.value;
          mapa = m;
          break;
        }
      }

      if (aba == null || mapa == null) {
        throw StateError('Não achei uma coluna de telefone reconhecível nessa planilha.');
      }

      final contatos = <({String telefone, String? nomeWhatsapp, String? origem})>[];
      final telefonesVistos = <String>{};
      var semTelefone = 0;
      var invalidos = 0;

      for (var i = 1; i < aba.rows.length; i++) {
        final row = aba.rows[i];
        final telefoneTexto = mapa.celula(row, 'telefone');
        if (telefoneTexto == null) {
          semTelefone++;
          continue;
        }
        final telefone = normalizarTelefoneParaAuth(telefoneTexto);
        if (telefone.length < 12 || telefone.length > 13) {
          invalidos++;
          continue;
        }
        if (!telefonesVistos.add(telefone)) continue; // duplicata na própria planilha, mantém a 1ª
        contatos.add((
          telefone: telefone,
          nomeWhatsapp: mapa.celula(row, 'nome'),
          origem: mapa.celula(row, 'origem'),
        ));
      }

      if (contatos.isEmpty) {
        throw StateError('Nenhum telefone válido reconhecido nessa planilha.');
      }

      if (!mounted) return;
      final confirmado = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Confirmar importação de contatos'),
          content: Text(
            '${contatos.length} contato${contatos.length == 1 ? '' : 's'} pronto${contatos.length == 1 ? '' : 's'} pra entrar nessa campanha.'
            '${semTelefone > 0 ? '\n$semTelefone linha(s) ignorada(s) por falta de telefone.' : ''}'
            '${invalidos > 0 ? '\n$invalidos linha(s) com telefone inválido.' : ''}\n\n'
            'Isso só adiciona a lista de acompanhamento — não cria cadastro de cliente nenhum.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Importar')),
          ],
        ),
      );
      if (confirmado != true || !mounted) return;

      final empresaId = context.read<AuthProvider>().empresaId;
      if (empresaId == null) throw StateError('Empresa não identificada.');

      await CampanhaAtivacaoRepository().importarContatos(
        campanhaId: widget.campanha.id,
        empresaId: empresaId,
        contatos: contatos,
      );

      await _recarregar();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${contatos.length} contatos adicionados à campanha.')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Erro ao importar: $e')));
      }
    } finally {
      if (mounted) setState(() => _processando = false);
    }
  }

  Future<void> _abrirFiltroClientes() async {
    final qtdAdicionados = await Navigator.of(context).push<int>(
      MaterialPageRoute(builder: (_) => FiltroClientesCampanhaScreen(campanha: widget.campanha)),
    );
    if (qtdAdicionados == null || qtdAdicionados == 0 || !mounted) return;
    await _recarregar();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$qtdAdicionados contato${qtdAdicionados == 1 ? '' : 's'} adicionados à campanha.')),
    );
  }

  Future<void> _arquivarCampanha() async {
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Arquivar campanha'),
        content: Text(
          'Arquivar "${widget.campanha.nome}"? Ela sai da lista principal, mas os contatos e o histórico '
          'continuam salvos — dá pra desarquivar depois em "Campanhas arquivadas".',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Arquivar')),
        ],
      ),
    );
    if (confirmou != true || !mounted) return;

    try {
      await CampanhaAtivacaoRepository().arquivar(widget.campanha.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível arquivar: $e')));
      }
    }
  }

  Future<void> _desarquivarCampanha() async {
    try {
      await CampanhaAtivacaoRepository().desarquivar(widget.campanha.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível desarquivar: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final arquivada = widget.campanha.arquivada;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.campanha.nome),
        actions: [
          IconButton(
            icon: const Icon(Icons.tune),
            tooltip: 'Personalizar card do contato',
            onPressed: _abrirConfigCartao,
          ),
          if (!arquivada)
            IconButton(
              icon: const Icon(Icons.filter_alt_outlined),
              tooltip: 'Filtrar clientes',
              onPressed: _abrirFiltroClientes,
            ),
          if (arquivada)
            IconButton(
              icon: const Icon(Icons.unarchive_outlined),
              tooltip: 'Desarquivar campanha',
              onPressed: _desarquivarCampanha,
            )
          else
            IconButton(
              icon: const Icon(Icons.archive_outlined),
              tooltip: 'Arquivar campanha',
              onPressed: _arquivarCampanha,
            ),
        ],
      ),
      floatingActionButton: arquivada
          ? null
          : FloatingActionButton.extended(
              onPressed: _processando ? null : _importarContatos,
              icon: const Icon(Icons.upload_file),
              label: const Text('Importar contatos'),
            ),
      body: RefreshIndicator(
        onRefresh: _recarregar,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (arquivada) ...[
                const AvisoBanner(
                  texto: 'Campanha arquivada — desarquive pra importar novos contatos.',
                  tipo: TipoAviso.alerta,
                ),
                const SizedBox(height: 16),
              ],
              _cartaoEnvioAutomatico(),
              const SizedBox(height: 8),
              _cartaoWhatsappOficial(),
              const SizedBox(height: 16),
              FutureBuilder<MetricasCampanha>(
                future: _futuroMetricas,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return EstadoErroLista(
                      mensagem: 'Não foi possível carregar as métricas: ${snapshot.error}',
                      onTentarNovamente: _recarregar,
                    );
                  }
                  if (!snapshot.hasData) {
                    return const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  return _PainelMetricas(m: snapshot.data!, onAbrirLista: _abrirListaMetrica);
                },
              ),
              const SizedBox(height: 24),
              Text('Contatos', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              FutureBuilder<List<ContatoCampanha>>(
                future: _futuroContatos,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return EstadoErroLista(
                      mensagem: 'Não foi possível carregar os contatos: ${snapshot.error}',
                      onTentarNovamente: _recarregar,
                    );
                  }
                  if (!snapshot.hasData) {
                    return const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  // _contatosCache é a cópia mutável de verdade — só é
                  // (re)inicializada a partir do Future na primeira resolução
                  // (ou depois de um _recarregar, que zera o cache).
                  _contatosCache ??= List.of(snapshot.data!);
                  final contatos = _contatosCache!;
                  if (contatos.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Nenhum contato importado ainda — use o botão "Importar contatos".'),
                    );
                  }
                  // Seleciona automaticamente o 1º contato ainda pendente (não
                  // o primeiro da lista, que pode já ter sido marcado como
                  // enviado numa sessão anterior) — só na primeira carga, sem
                  // sobrescrever se o usuário já escolheu outro contato.
                  if (!_primeiraSelecaoFeita) {
                    _primeiraSelecaoFeita = true;
                    final pendentes = contatos.where((c) => !c.enviado);
                    final primeiro = pendentes.isNotEmpty ? pendentes.first : contatos.first;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _selecionarContato(primeiro);
                    });
                  }
                  ContatoCampanha? selecionado;
                  for (final c in contatos) {
                    if (c.contatoId == _contatoSelecionadoId) {
                      selecionado = c;
                      break;
                    }
                  }
                  final enviados = contatos.where((c) => c.enviado).length;
                  final contatosExibidos =
                      _esconderEnviados ? contatos.where((c) => !c.enviado).toList() : contatos;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _PainelMensagem(
                        contato: selecionado,
                        controller: _mensagemController,
                        onEnviar: selecionado == null ? null : () => _abrirWhatsApp(selecionado!.telefone),
                        onRestaurarPadrao:
                            selecionado == null ? null : () => _restaurarSugestaoPadrao(selecionado!),
                        onSalvarPadrao: () => _salvarComoPadrao(selecionado),
                        mostrarDicaProduto: _personalizaPorProduto,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('$enviados de ${contatos.length} enviados', style: Theme.of(context).textTheme.bodyMedium),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('Esconder enviados', style: TextStyle(fontSize: 13)),
                              Switch(
                                value: _esconderEnviados,
                                onChanged: _alterarEsconderEnviados,
                              ),
                            ],
                          ),
                        ],
                      ),
                      if (contatosExibidos.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: Text('Todos os contatos já foram marcados como enviados 🎉')),
                        )
                      else
                        ...contatosExibidos.map((c) => _CartaoContato(
                              key: ValueKey(c.contatoId),
                              c: c,
                              selecionado: c.contatoId == _contatoSelecionadoId,
                              camposVisiveis: _camposCartao,
                              detalhes: _detalhes[c.contatoId],
                              onSelecionar: () => _selecionarContato(c),
                              onMarcarEnviado: (enviado) => _marcarEnviado(c, enviado),
                            )),
                    ],
                  );
                },
              ),
              const SizedBox(height: 80), // espaço pro FAB não cobrir o último item
            ],
          ),
        ),
      ),
    );
  }
}

/// Assinatura de `_CampanhaDetalheScreenState._abrirListaMetrica` — extraída
/// aqui só pra dar nome ao tipo do callback que `_PainelMetricas` recebe.
typedef AbrirListaMetrica = void Function({
  required String titulo,
  required bool Function(ContatoCampanha) filtro,
  required String Function(ContatoCampanha) subtitulo,
});

class _PainelMetricas extends StatelessWidget {
  final MetricasCampanha m;
  final AbrirListaMetrica onAbrirLista;
  const _PainelMetricas({required this.m, required this.onAbrirLista});

  String _pct(int parte, int total) => total == 0 ? '—' : '${(parte / total * 100).toStringAsFixed(0)}%';

  String _subtituloPedidos(ContatoCampanha c) =>
      '${c.qtdPedidos} pedido(s) · ${_formatarReais(c.valorGasto)}';

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        _Metrica('Receberam', '${m.enviados} de ${m.totalContatos}'),
        _Metrica(
          'Têm conta no site',
          '${m.ativados} (${_pct(m.ativados, m.enviados)})',
          onTap: () => onAbrirLista(
            titulo: 'Têm conta no site',
            filtro: (c) => c.ativou && c.enviado,
            subtitulo: (c) => c.telefone,
          ),
        ),
        _Metrica(
          'Compraram em 14 dias',
          '${m.comPedido} (${_pct(m.comPedido, m.enviados)})',
          onTap: () => onAbrirLista(
            titulo: 'Fizeram pedido',
            filtro: (c) => c.qtdPedidos > 0,
            subtitulo: _subtituloPedidos,
          ),
        ),
        _Metrica(
          'Recompraram',
          '${m.recompraram}',
          onTap: () => onAbrirLista(
            titulo: 'Recompraram',
            filtro: (c) => c.qtdPedidos > 1,
            subtitulo: _subtituloPedidos,
          ),
        ),
        _Metrica('Vendido em 14 dias', _formatarReais(m.valorTotal)),
        if (m.controleContatos > 0)
          _Metrica(
            'Com × sem mensagem',
            m.controleMaduros < 10
                ? 'Aguardando (${m.controleContatos} sem msg)'
                : '${_pct(m.enviadosDesdeEntradaComPedido, m.enviadosMaduros)} × '
                    '${_pct(m.controleComPedido, m.controleMaduros)}',
          ),
        _Metrica('Ticket médio', _formatarReais(m.ticketMedio)),
        _Metrica(
          'Carrinho abandonado',
          '${m.carrinhoAbandonado}',
          onTap: () => onAbrirLista(
            titulo: 'Carrinho abandonado',
            filtro: (c) => c.temCarrinhoAbandonado,
            subtitulo: (c) => c.telefone,
          ),
        ),
        _Metrica(
          'Favoritou sem comprar',
          '${m.favoritosSemCompra}',
          onTap: () => onAbrirLista(
            titulo: 'Favoritou sem comprar',
            filtro: (c) => c.temFavoritoSemCompra,
            subtitulo: (c) => c.telefone,
          ),
        ),
        _Metrica('Pedidos site × WhatsApp', '${m.pedidosSite} × ${m.pedidosWhatsapp}'),
      ],
    );
  }
}

class _Metrica extends StatelessWidget {
  final String rotulo;
  final String valor;
  final VoidCallback? onTap;
  const _Metrica(this.rotulo, this.valor, {this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 160,
      child: Card(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(rotulo, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    ),
                    if (onTap != null)
                      Icon(Icons.chevron_right, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ],
                ),
                const SizedBox(height: 4),
                Text(valor, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tags de perfil (vip/regular/inativo) — mesmo vocabulário de
/// `clientes.segmento`/`calcular_segmento_cliente()` no banco, reaproveitado
/// aqui pra contatos ainda sem cadastro real. Cor e rótulo só têm efeito
/// visual, não afetam nenhuma lógica de negócio.
(String, Color) _rotuloECorPerfil(String? perfil) {
  switch (perfil) {
    case 'vip':
      return ('VIP', Colors.amber.shade800);
    case 'inativo':
      return ('Inativo', Colors.grey.shade600);
    case 'regular':
      return ('Regular', Colors.blue.shade700);
    // campanhas de lote (Voltei, Natal): quem comprou no Natal passado e quem tem 3+ pedidos
    case 'natal_25':
      return ('Comprou no Natal 25', Colors.red.shade700);
    case 'fiel':
      return ('Fiel', Colors.amber.shade800);
    default:
      return ('', Colors.transparent);
  }
}

/// Saudação inicial ("Oi, Fulano!"/"Oi!") — extraída à parte porque também
/// é usada isoladamente pra trocar só o nome ao navegar entre contatos sem
/// perder o resto do texto que o usuário já editou (ver _selecionarContato).
String _saudacao(String? nome) {
  final partesNome = (nome ?? '').trim().split(RegExp(r'\s+'));
  final primeiroNome = partesNome.isEmpty || partesNome.first.isEmpty ? '' : partesNome.first;
  return primeiroNome.isEmpty ? 'Oi!' : 'Oi, $primeiroNome!';
}

/// Casa exatamente o formato gerado por [_saudacao], sempre no início do
/// texto — "Oi!" ou "Oi, Nome!" (nome sem vírgula/exclamação/quebra de linha).
final _regexSaudacao = RegExp(r'^(Oi!|Oi, [^\n!]+!)');

/// Mensagem inicial sugerida quando o contato ainda não tem um rascunho
/// salvo — varia por perfil porque quem já comprou bastante recentemente
/// (vip/regular) e quem sumiu há mais de 90 dias (inativo) merecem tom
/// diferente (ver discussão da migração Kyte: "sentimos sua falta" só faz
/// sentido pra quem realmente sumiu).
String _mensagemPadrao({required String? nome, required String? perfil, required String loja, String? site}) {
  final saudacao = _saudacao(nome);
  if (site == null) {
    return perfil == 'inativo'
        ? '$saudacao Aqui é da $loja 🐾 Faz um tempinho que a gente não se fala! Precisando de alguma coisa pro seu '
            'pet, é só responder por aqui 🐶🐱'
        : '$saudacao Aqui é da $loja 🐾 Passando pra lembrar que estamos por aqui pro que o seu pet precisar. '
            'É só responder esta mensagem!';
  }
  switch (perfil) {
    case 'vip':
      return '$saudacao Aqui é da $loja 🐾 Você é um dos nossos clientes mais fiéis, por isso quero te contar '
          'em primeira mão: agora dá pra pedir pelo nosso site novo, com Pix e acompanhamento em tempo real: '
          '$site';
    case 'inativo':
      return '$saudacao Aqui é da $loja 🐾 Faz um tempinho que a gente não se fala! Ficamos com site novo, '
          'bem mais prático — catálogo completo, Pix e acompanhamento do pedido: $site '
          'Dá uma olhada quando puder 🐶🐱';
    default:
      return '$saudacao Aqui é da $loja 🐾 Agora você pode fazer seu pedido pelo nosso site novo, com Pix e '
          'acompanhamento em tempo real: $site';
  }
}

/// Frase citando até 3 produtos por nome ("Ração X, Antipulgas Y e mais 2
/// itens" a partir do 4º) — reaproveitada tanto na sugestão automática
/// quanto na substituição do token `{produtos}` num padrão salvo (ver
/// _salvarComoPadrao/_textoInicial).
String _fraseProdutos(List<String> produtos) {
  const maxNomeados = 3;
  final nomeados = produtos.take(maxNomeados).toList();
  final restantes = produtos.length - nomeados.length;
  if (nomeados.length == 1) return nomeados.first;
  if (restantes <= 0) {
    return '${nomeados.sublist(0, nomeados.length - 1).join(', ')} e ${nomeados.last}';
  }
  return '${nomeados.join(', ')} e mais $restantes item${restantes == 1 ? '' : 's'}';
}

/// Sugestão pra "Prontos pra recompra"/"Segunda Chance" sem padrão salvo —
/// cita os produtos vencidos desse contato (só os nomes; os dias/ciclo
/// ficam só na nota interna, ver [ContatoCampanha.mensagemPersonalizada]) e
/// puxa pro "Comprar novamente". Mesmo texto que o usuário salvou como
/// padrão na "Prontos" (20/10), pras duas campanhas falarem igual.
String _mensagemProntosRecompra({required String? nome, required List<String> produtos}) {
  return '${_saudacao(nome)} Tudo bem? 🐾\n\n'
      'Já está perto do período em que você costuma repor *${_fraseProdutos(produtos)}* do seu pet.\n\n'
      'Quer que eu repita seu último pedido?';
}

/// Início do bloco de links — também usado pra tirar o bloco antes de
/// salvar o texto como padrão da campanha (ver [_salvarComoPadrao]).
const _marcadorLinksSite = 'Se preferir pedir pelo site';

/// Links dos mesmos produtos que [_fraseProdutos] cita (até 3), no formato
/// curto `/produto/<id>` — o site resolve pela loja do domínio e redireciona
/// pra URL completa com o nome. Com 1 produto, link sozinho; com mais, cada
/// link leva o nome curto pra o cliente saber qual é qual. Sem site, vazio.
String _blocoLinksSite(String? site, List<ProdutoLinkCampanha> produtos) {
  if (site == null || produtos.isEmpty) return '';
  final base = '${site.startsWith('http') ? '' : 'https://'}${site.replaceAll(RegExp(r'/+$'), '')}';
  final nomeados = produtos.take(3).toList();
  if (nomeados.length == 1) {
    return '\n\n$_marcadorLinksSite, é só tocar aqui 👇\n$base/produto/${nomeados.first.id}';
  }
  final linhas = nomeados.map((p) => '👉 ${p.rotulo}: $base/produto/${p.id}').join('\n');
  return '\n\n$_marcadorLinksSite:\n$linhas';
}

/// Validade do cupom TODEVOLTA nessa campanha — fixa aqui porque essa
/// função já é especial-casada só pra essa campanha (`reativacao_brinde`,
/// ver [_textoInicial]); se o prazo mudar, é só atualizar essa constante
/// (não precisa reemitir o cupom pra mudar o texto).
const _validadeCupomTodevolta = '26/09';

/// Sugestão pra campanha "Volta com a gente — Brinde TODEVOLTA": quando dá
/// pra saber a espécie do pet pelo histórico de compras (ver
/// `filtrar_clientes_campanha`/população da campanha), manda 1 produto só —
/// menos decisão pro cliente, mais chance de conversão (recomendação
/// validada com pesquisa de marketing: 18/09). Sem sinal claro de espécie
/// (ou espécie mista no histórico), `produtosBrinde` vem com os 2 nomes e
/// cai na versão "escolha um dos dois".
String _mensagemReativacaoBrinde({required String? nome, required List<String> produtosBrinde, String? site}) {
  final saudacao = _saudacao(nome);
  final link = site == null ? '' : '👉 $site\n\n';
  if (produtosBrinde.length == 1) {
    return '$saudacao Tudo bem? 🐾\n\n'
        'Faz um tempo que você não aparece por aqui, então a gente separou um *mimo* pra você na sua volta. 😊\n\n'
        'No seu próximo pedido, *${produtosBrinde.first}* fica *por nossa conta* em compras a partir de *R\$99*.\n\n'
        'É só adicionar ao carrinho e usar o cupom *TODEVOLTA*.\n\n'
        '$link'
        '*Válido até $_validadeCupomTodevolta.*';
  }
  final opcoes = produtosBrinde.asMap().entries.map((e) {
    const numeros = ['1️⃣', '2️⃣', '3️⃣'];
    final numero = e.key < numeros.length ? numeros[e.key] : '${e.key + 1}.';
    return '$numero ${e.value}';
  }).join('\n');
  return '$saudacao Tudo bem? 🐾\n\n'
      'Faz um tempo que você não aparece por aqui, então a gente separou um *mimo* pra você na sua volta. 😊\n\n'
      'Você pode escolher um desses dois:\n$opcoes\n\n'
      'É só adicionar o escolhido ao carrinho e usar o cupom *TODEVOLTA* — fica *por nossa conta* em pedidos a partir de *R\$99*.\n\n'
      '$link'
      '*Válido até $_validadeCupomTodevolta.*';
}

/// Painel fixo com a mensagem única (pedido do usuário: mais fácil ajustar
/// o texto de uma vez do que campo por campo em cada um dos 269 contatos).
/// Ao selecionar um contato na lista abaixo, o texto é reescrito com o
/// nome+perfil dele — o nome é só um ponto de partida editável, não uma
/// trava (existe contato com nome salvo errado no cadastro original).
class _PainelMensagem extends StatelessWidget {
  final ContatoCampanha? contato;
  final TextEditingController controller;
  final VoidCallback? onEnviar;
  final VoidCallback? onRestaurarPadrao;
  final VoidCallback onSalvarPadrao;
  final bool mostrarDicaProduto;
  const _PainelMensagem({
    required this.contato,
    required this.controller,
    required this.onEnviar,
    required this.onRestaurarPadrao,
    required this.onSalvarPadrao,
    this.mostrarDicaProduto = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = contato;
    return Card(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    c == null
                        ? 'Selecione um contato na lista abaixo'
                        : 'Enviando para ${c.nomeCliente ?? c.nomeWhatsapp ?? c.telefone}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (onRestaurarPadrao != null)
                  TextButton.icon(
                    onPressed: onRestaurarPadrao,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Usar sugestão padrão', style: TextStyle(fontSize: 12)),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                  ),
              ],
            ),
            if (c?.estoqueUltimoProduto != null) ...[
              const SizedBox(height: 4),
              IndicadorEstoqueCampanha(contato: c!),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              maxLines: 4,
              minLines: 2,
              decoration: const InputDecoration(
                labelText: 'Mensagem pra enviar',
                border: OutlineInputBorder(),
                isDense: true,
                fillColor: Colors.white,
                filled: true,
              ),
            ),
            if (mostrarDicaProduto)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  'Pra manter o produto certo de cada cliente ao salvar, deixe a frase do produto como veio (ou '
                  'escreva {produtos} no lugar) — o resto do texto pode editar à vontade.',
                  style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onSalvarPadrao,
                icon: const Icon(Icons.bookmark_outline, size: 16),
                label: const Text('Salvar como padrão da campanha', style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onEnviar,
                icon: const Icon(Icons.chat, size: 18),
                label: const Text('Enviar no WhatsApp'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mostra se o produto citado na mensagem (último pedido do cliente) tem
/// estoque. Só informa: quem está sem estoque continua na lista (Lucas, 08/12).
class IndicadorEstoqueCampanha extends StatelessWidget {
  final ContatoCampanha contato;
  const IndicadorEstoqueCampanha({super.key, required this.contato});

  @override
  Widget build(BuildContext context) {
    final estoque = contato.estoqueUltimoProduto ?? 0;
    final tem = estoque > 0;
    final cor = tem ? Colors.green.shade800 : Colors.red.shade700;
    final qtd = estoque == estoque.roundToDouble() ? estoque.toInt().toString() : estoque.toString().replaceAll('.', ',');
    final produto = contato.produtosPendentes.isEmpty ? '' : ' · ${contato.produtosPendentes.first}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(tem ? Icons.check_circle : Icons.cancel, size: 16, color: cor),
        const SizedBox(width: 4),
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(
                text: tem ? 'Em estoque: $qtd' : 'Sem estoque',
                style: TextStyle(fontWeight: FontWeight.bold, color: cor),
              ),
              TextSpan(text: produto),
            ]),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    );
  }
}

class _CartaoContato extends StatefulWidget {
  final ContatoCampanha c;
  final bool selecionado;
  final Set<CampoCartaoContato> camposVisiveis;
  final DetalhesContatoCampanha? detalhes;
  final VoidCallback onSelecionar;
  final Future<void> Function(bool enviado) onMarcarEnviado;
  const _CartaoContato({
    super.key,
    required this.c,
    required this.selecionado,
    required this.camposVisiveis,
    this.detalhes,
    required this.onSelecionar,
    required this.onMarcarEnviado,
  });

  @override
  State<_CartaoContato> createState() => _CartaoContatoState();
}

class _CartaoContatoState extends State<_CartaoContato> {
  bool _atualizandoEnviado = false;

  static const _nomesCanal = {
    'loja_fisica': 'loja',
    'app': 'loja',
    'site_proprio': 'site',
    'site': 'site',
    'whatsapp': 'WhatsApp',
    'ifood': 'iFood',
    '99food': '99Food',
  };

  static String _haQuanto(DateTime d) {
    final dias = DateTime.now().difference(d).inDays;
    if (dias <= 0) return 'hoje';
    if (dias == 1) return 'ontem';
    if (dias < 60) return 'há $dias dias';
    final meses = (dias / 30).floor();
    return 'há $meses meses';
  }

  static String _dataCurta(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';

  /// Linhas de compras, pets e contato recente (cada uma só se o campo
  /// estiver ligado no "Personalizar card" e tiver dado).
  List<Widget> _linhasDetalhes(BuildContext context, DetalhesContatoCampanha d) {
    final cor = Theme.of(context).colorScheme.onSurfaceVariant;
    final estilo = TextStyle(fontSize: 12, color: cor);
    Widget linha(IconData icone, String texto, {int maxLinhas = 2}) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icone, size: 14, color: cor)),
              const SizedBox(width: 6),
              Expanded(child: Text(texto, style: estilo, maxLines: maxLinhas, overflow: TextOverflow.ellipsis)),
            ],
          ),
        );
    final campos = widget.camposVisiveis;
    final linhas = <Widget>[];

    if (campos.contains(CampoCartaoContato.compras)) {
      if (d.pedidos == 0) {
        linhas.add(linha(Icons.shopping_bag_outlined, 'Nenhum pedido registrado'));
      } else {
        final total = d.totalGasto != null ? ' · ${_formatarReais(d.totalGasto!)} no total' : '';
        final desde = d.primeiroPedidoEm != null && d.pedidos > 1 ? ' · cliente desde ${d.primeiroPedidoEm!.month.toString().padLeft(2, '0')}/${d.primeiroPedidoEm!.year}' : '';
        linhas.add(linha(Icons.shopping_bag_outlined, '${d.pedidos} pedido${d.pedidos == 1 ? '' : 's'}$total$desde'));
        if (d.ultimoPedidoEm != null) {
          final canal = _nomesCanal[d.ultimoCanal] ?? d.ultimoCanal;
          final valor = d.ultimoValor != null ? ' · ${_formatarReais(d.ultimoValor!)}' : '';
          final itens = d.ultimoItens != null ? ': ${d.ultimoItens}' : '';
          linhas.add(linha(Icons.history,
              'Último ${_haQuanto(d.ultimoPedidoEm!)} (${_dataCurta(d.ultimoPedidoEm!)})${canal != null ? ' pelo $canal' : ''}$valor$itens'));
        }
      }
    }

    if (campos.contains(CampoCartaoContato.pets)) {
      if (d.pets != null) {
        linhas.add(linha(Icons.pets, d.pets!));
      } else if (d.compraPara != null) {
        linhas.add(linha(Icons.pets, 'Sem pet cadastrado · compra pra ${d.compraPara}'));
      }
    }

    if (campos.contains(CampoCartaoContato.contatoRecente)) {
      if (d.ultimaMsgEm != null) {
        final quem = d.ultimaMsgDe == 'cliente' ? 'Cliente escreveu' : 'Loja mandou';
        final texto = d.ultimaMsgTexto != null ? ': "${d.ultimaMsgTexto}"' : '';
        linhas.add(linha(Icons.chat_bubble_outline, '$quem ${_haQuanto(d.ultimaMsgEm!)} (${_dataCurta(d.ultimaMsgEm!)})$texto'));
      } else {
        linhas.add(linha(Icons.chat_bubble_outline, 'Nunca conversou no WhatsApp da loja'));
      }
      if (d.outrasCampanhas.isNotEmpty) {
        final lista = d.outrasCampanhas
            .map((o) => '${o.nome.split(' — ').first} (${_dataCurta(o.enviadoEm)}, ${o.respondeu ? 'respondeu' : 'não respondeu'})')
            .join(' · ');
        linhas.add(linha(Icons.campaign_outlined, 'Recebeu: $lista', maxLinhas: 3));
      }
    }
    return linhas;
  }

  Future<void> _alternarEnviado(bool? valor) async {
    final novoValor = valor ?? false;
    setState(() => _atualizandoEnviado = true);
    try {
      await widget.onMarcarEnviado(novoValor);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível atualizar: $e')));
      }
    } finally {
      if (mounted) setState(() => _atualizandoEnviado = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final enviado = c.enviado;
    final status = !c.ativou
        ? (c.qtdPedidos == 0
            ? ('Não ativou', Colors.grey)
            // Comprou por outro canal (WhatsApp/loja física) sem nunca ter
            // criado conta no site — achado real: aparecia como "Não ativou"
            // sem pedido nenhum, escondendo que o cliente continua ativo.
            : ('Não ativou — ${c.qtdPedidos} pedido${c.qtdPedidos == 1 ? '' : 's'}', Colors.blueGrey))
        : c.qtdPedidos == 0
            ? ('Ativou, sem pedido', Colors.orange)
            : ('Ativou — ${c.qtdPedidos} pedido${c.qtdPedidos == 1 ? '' : 's'}', Colors.green);
    final (rotuloPerfil, corPerfil) = _rotuloECorPerfil(c.perfil);

    return Card(
      shape: widget.selecionado
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
              side: BorderSide(color: Theme.of(context).colorScheme.primary, width: 2),
            )
          : null,
      child: InkWell(
        onTap: widget.onSelecionar,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        Text(
                          c.nomeCliente ?? c.nomeWhatsapp ?? c.telefone,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            decoration: enviado ? TextDecoration.lineThrough : null,
                            color: enviado ? Theme.of(context).colorScheme.onSurfaceVariant : null,
                          ),
                        ),
                        if (rotuloPerfil.isNotEmpty)
                          Chip(
                            label: Text(rotuloPerfil, style: const TextStyle(fontSize: 11, color: Colors.white)),
                            backgroundColor: corPerfil,
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                      ],
                    ),
                    if (c.estoqueUltimoProduto != null) ...[
                      const SizedBox(height: 4),
                      IndicadorEstoqueCampanha(contato: c),
                    ],
                    if (widget.camposVisiveis.contains(CampoCartaoContato.telefone)) ...[
                      const SizedBox(height: 2),
                      Text(
                        '${_formatarTelefoneExibicao(c.telefone)}${c.origem != null ? ' — ${c.origem}' : ''}',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ],
                    if (widget.detalhes != null) ..._linhasDetalhes(context, widget.detalhes!),
                    if (widget.camposVisiveis.contains(CampoCartaoContato.valorReferencia) &&
                        c.valorReferencia != null &&
                        c.valorReferencia! > 0)
                      Text(
                        'Gastou ${_formatarReais(c.valorReferencia!)} no histórico',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    // Nota interna (motivo/detalhe de por que esse contato está na
                    // campanha) — nunca vai na mensagem, é só referência pra quem
                    // vai decidir se manda agora ou espera (ex: dias desde a
                    // última compra x ciclo previsto, na campanha de recompra).
                    if (widget.camposVisiveis.contains(CampoCartaoContato.notaInterna) &&
                        c.mensagemPersonalizada != null &&
                        c.mensagemPersonalizada!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          c.mensagemPersonalizada!,
                          style: TextStyle(
                            fontSize: 11,
                            fontStyle: FontStyle.italic,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (widget.camposVisiveis.contains(CampoCartaoContato.status))
                    Text(status.$1, style: TextStyle(color: status.$2, fontSize: 12, fontWeight: FontWeight.bold)),
                  if (widget.camposVisiveis.contains(CampoCartaoContato.pedidosNaCampanha) && c.qtdPedidos > 0)
                    Text(_formatarReais(c.valorGasto), style: const TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  if (_atualizandoEnviado)
                    const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Enviei', style: TextStyle(fontSize: 12)),
                        Checkbox(value: enviado, onChanged: _alternarEnviado, visualDensity: VisualDensity.compact),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
