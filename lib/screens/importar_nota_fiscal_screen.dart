import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;

import '../config/supabase_config.dart';
import '../utils/busca_utils.dart';
import '../models/entrada.dart';
import '../models/fornecedor.dart';
import '../models/pedido_compra.dart';
import '../models/produto.dart';
import '../providers/auth_provider.dart';
import '../providers/entrada_provider.dart';
import '../providers/fornecedor_provider.dart';
import '../providers/pedido_compra_provider.dart';
import '../providers/produto_provider.dart';
import '../repositories/nfe_pendente_entrada_repository.dart';
import '../repositories/pedido_compra_repository.dart';
import '../repositories/produto_fornecedor_repository.dart';
import '../services/nfe_xml_parser.dart';
import '../utils/formatadores_input.dart';
import '../utils/leitor_codigo_barras.dart';
import '../utils/nfe_chave_acesso_validator.dart';
import '../utils/produto_validators.dart';
import '../widgets/aviso_banner.dart';
import 'analise_produtos_screen.dart';
import 'cadastro_produto_screen.dart';
import 'despesas_screen.dart';
import 'notas_pendentes_entrada_screen.dart';

final _moeda = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
final _data = DateFormat('dd/MM/yyyy');

String _formatarData(DateTime data) =>
    '${data.day.toString().padLeft(2, '0')}/${data.month.toString().padLeft(2, '0')}/${data.year}';

/// Só aceita data completa (DD/MM/AAAA) e válida — dígitos parciais
/// enquanto o usuário ainda está digitando retornam null sem reclamar.
DateTime? _parsearData(String texto) {
  final partes = texto.split('/');
  if (partes.length != 3 || partes[2].length != 4) return null;
  final dia = int.tryParse(partes[0]);
  final mes = int.tryParse(partes[1]);
  final ano = int.tryParse(partes[2]);
  if (dia == null || mes == null || ano == null) return null;
  final data = DateTime(ano, mes, dia);
  if (data.day != dia || data.month != mes || data.year != ano) return null;
  return data;
}

String _formatarFator(double fator) => fator.toStringAsFixed(2).replaceAll('.', ',');

String _formatarQuantidade(double q) => q == q.roundToDouble() ? q.toStringAsFixed(0) : q.toStringAsFixed(2).replaceAll('.', ',');

/// Compara custo por centavo (não `!=`/`==` direto em `double`) — o custo do
/// item da nota agora é uma conta com várias somas/divisões (produto +
/// ICMS-ST/FCP-ST/IPI, dividido pela quantidade), então frequentemente cai
/// em algo tipo 11.200000000000001 em vez de 11.2 exato. Achado real 15/09:
/// isso fazia o aviso de "custo mudou" aparecer mostrando o MESMO valor dos
/// dois lados (ex: "era 11,20 → nota traz 11,20"), porque a diferença real
/// é menor que 1 centavo mas ainda diferente de zero pro Dart.
bool _custosDivergem(double a, double b) => (a * 100).round() != (b * 100).round();

enum _FiltroItens { todos, vinculo, custoMaior, prontos }

/// Importa uma NF-e (XML) de um fornecedor: casa os itens por código de
/// barras contra os produtos já cadastrados, mostra uma prévia — separada
/// em pendentes/prontos, com o produto vinculado sempre visível por nome
/// (e o vínculo sempre trocável, mesmo já casado, pra corrigir um EAN
/// cadastrado errado), quantidade/custo editáveis, validade digitada,
/// aviso de custo divergente, fator de custo do fornecedor ajustável ali
/// mesmo — e parcelas que virarão boletos/despesas. Um resumo final
/// confirma o que vai acontecer antes de gravar (soma no estoque via
/// trigger no banco + uma `Despesa` por parcela). Também cobre PDF/DANFE
/// impressa sem XML anexo: busca por chave de acesso (44 dígitos, lida por
/// câmera ou digitada) via a edge function `buscar-nfe-por-chave`, que
/// consulta o webservice oficial NFeDistribuicaoDFe da Sefaz (certificado
/// A1 da empresa) através de um workflow n8n — ver
/// `integrations/n8n/nfe-buscar-por-chave-sefaz.json`.
class ImportarNotaFiscalScreen extends StatefulWidget {
  /// Quando aberta a partir de um Pedido de Compra confirmado ("Confirmar
  /// recebimento"), a entrada gerada fica linkada a esse pedido
  /// (`entradas.pedido_compra_id`) e o pedido é marcado como recebido ao
  /// final — reaproveita esse fluxo já testado em vez de duplicar a
  /// lógica de dar entrada em outro lugar.
  final PedidoCompra? pedidoCompra;

  /// XML de uma nota que o poll da Sefaz já baixou (ver tela de Notas
  /// Fiscais, "Chegou da Sefaz") — abre direto na conferência e, ao
  /// confirmar ou cancelar, volta pra tela de origem.
  final String? xmlInicial;

  /// PC: a conferência aparece ao lado da lista de notas (tela de Notas
  /// Fiscais), sem barra de título própria. Concluir/cancelar chamam os
  /// callbacks em vez de fechar a tela.
  final bool embutida;
  final VoidCallback? onConcluida;
  final VoidCallback? onCancelar;

  /// Fica true quando o usuário mexe em algo desta conferência (pra quem
  /// embute avisar antes de trocar de nota e perder o que foi feito).
  final ValueNotifier<bool>? alterada;

  const ImportarNotaFiscalScreen({
    super.key,
    this.pedidoCompra,
    this.xmlInicial,
    this.embutida = false,
    this.onConcluida,
    this.onCancelar,
    this.alterada,
  });

  @override
  State<ImportarNotaFiscalScreen> createState() => _ImportarNotaFiscalScreenState();
}

class _ImportarNotaFiscalScreenState extends State<ImportarNotaFiscalScreen> {
  bool _processando = false;
  NfeImportada? _nfe;
  List<ItemEntrada> _itensResolvidos = [];
  Fornecedor? _fornecedorExistente;

  /// O CNPJ da nota não bateu com nenhum cadastro e o usuário apontou um
  /// fornecedor cadastrado à mão (sem CNPJ): ao confirmar, grava o CNPJ nele
  /// em vez de criar outro. Achado 16/11: "MEGARIO" (à mão, com os pedidos)
  /// e "MEGA RIO LOGISTICA…" (criado pela nota) — a nota não achava o pedido.
  bool _gravarCnpjNoFornecedor = false;
  Map<String, String> _produtoIdPorCodigoFornecedor = {};

  /// Itens que já foram marcados como uso interno/bonificação em notas
  /// anteriores (`itens_nfe_uso_interno`) — a próxima nota já vem marcada.
  Set<String> _chavesUsoInterno = {};
  // Embalagem já ensinada por código do fornecedor (ex.: caixa com 12) e a
  // vigente por item desta nota — 1 (ausente) = sem conversão.
  Map<String, int> _embalagemPorCodigoFornecedor = {};
  final Map<int, int> _embalagemPorItem = {};
  final Map<int, TextEditingController> _embalagemControllers = {};
  final Map<int, TextEditingController> _validadeControllers = {};
  final Map<int, TextEditingController> _quantidadeControllers = {};
  final Map<int, TextEditingController> _custoControllers = {};
  // Itens com quantidade/custo editados manualmente não são recalculados
  // quando o fator de custo do fornecedor muda — senão um ajuste manual
  // seria silenciosamente perdido ao mexer no fator.
  final Set<int> _itensComValorManual = {};
  late final TextEditingController _fatorController;
  final _chaveAcessoController = TextEditingController();
  int? _pendentesCount;

  /// Pedidos de compra em aberto (enviado/confirmado) do fornecedor da
  /// nota — quando a nota não veio já a partir de um pedido, pergunta se
  /// é de algum deles. Ligar fecha o pedido (sai de "a caminho" na
  /// sugestão de compra), mede o prazo real de entrega e grava quanto
  /// chegou de cada item.
  List<PedidoCompra> _pedidosAbertos = [];
  PedidoCompra? _pedidoEscolhido;

  PedidoCompra? get _pedidoDaNota => widget.pedidoCompra ?? _pedidoEscolhido;

  bool get _temPreVia => _nfe != null;

  /// Filtro do resumo no topo da conferência e itens "prontos" que o
  /// usuário abriu pra editar (os prontos sem divergência ficam
  /// compactos — numa nota de 40 itens, mostrar 4 campos em cada um
  /// enterrava os poucos que precisam de atenção).
  _FiltroItens _filtroItens = _FiltroItens.todos;
  final Set<int> _itensExpandidos = {};

  /// Nota de bonificação (compre 1 ganhe 1, brinde): itens entram no
  /// estoque sem custo — o valor da nota é só fiscal, não é pago.
  bool get _ehBonificacao => _nfe?.bonificacao ?? false;

  /// Custo médio de cada produto depois de somar as unidades grátis desta
  /// nota ao estoque que já existe: (estoque × custo atual) ÷ (estoque +
  /// unidades grátis). Produto sem estoque pago (≤ 0) fica de fora — não
  /// tem de onde tirar a média; normalmente é porque a nota de compra
  /// ainda não foi importada. Agrupa por produto (mesma linha repetida na
  /// nota soma as quantidades antes da conta, senão a média seria feita 2x).
  ({Map<String, double> medios, Set<String> semEstoquePago}) _custosMediosBonificacao(
    Map<String, Produto> produtos,
  ) {
    final gratisPorProduto = <String, double>{};
    for (final item in _itensResolvidos) {
      if (!item.casado || item.quantidade <= 0) continue;
      gratisPorProduto[item.produtoId!] = (gratisPorProduto[item.produtoId!] ?? 0) + item.quantidade;
    }
    final medios = <String, double>{};
    final semEstoquePago = <String>{};
    gratisPorProduto.forEach((produtoId, gratis) {
      final produto = produtos[produtoId];
      if (produto == null) return;
      final estoque = produto.estoqueAtual;
      if (estoque <= 0) {
        semEstoquePago.add(produtoId);
        return;
      }
      medios[produtoId] = ((estoque * produto.custo) / (estoque + gratis) * 100).round() / 100;
    });
    return (medios: medios, semEstoquePago: semEstoquePago);
  }

  Map<String, Produto> get _produtosPorId => {
        for (final p in context.read<ProdutoProvider>().produtos)
          if (p.id != null) p.id!: p,
      };

  @override
  void initState() {
    super.initState();
    _fatorController = TextEditingController(text: _formatarFator(1.0));
    _carregarContagemPendentes();
    final xmlInicial = widget.xmlInicial;
    if (xmlInicial != null) {
      _processando = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _processarXml(xmlInicial));
    }
  }

  /// Só a contagem, pra mostrar no botão sem esperar carregar (e parsear)
  /// todas as notas antes de a tela inicial aparecer.
  Future<void> _carregarContagemPendentes() async {
    try {
      final pendentes = await NfePendenteEntradaRepository().listar();
      if (mounted) setState(() => _pendentesCount = pendentes.length);
    } catch (_) {
      // Falha aqui não deve travar a tela de importação normal (scan/XML
      // continuam funcionando) - só o atalho de pendentes fica indisponível.
      if (mounted) setState(() => _pendentesCount = 0);
    }
  }

  Future<void> _abrirNotasPendentes() async {
    final xml = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const NotasPendentesEntradaScreen()),
    );
    if (!mounted) return;
    // Na lista dá pra dispensar nota que não é mercadoria — contagem muda
    // mesmo quando volta sem escolher nenhuma pra importar.
    if (xml == null) {
      _carregarContagemPendentes();
      return;
    }
    await _processarXml(xml);
  }

  /// Campos da tabela do PC por coluna+linha — Enter desce pra mesma coluna.
  final Map<String, FocusNode> _focosPc = {};
  FocusNode _focoPc(String coluna, int linha) =>
      _focosPc.putIfAbsent('$coluna-$linha', () => FocusNode(debugLabel: 'nfe-$coluna-$linha'));

  @override
  void dispose() {
    for (final f in _focosPc.values) {
      f.dispose();
    }
    _limparControllers();
    _fatorController.dispose();
    _chaveAcessoController.dispose();
    super.dispose();
  }

  void _limparControllers() {
    for (final c in [
      ..._validadeControllers.values,
      ..._quantidadeControllers.values,
      ..._custoControllers.values,
      ..._embalagemControllers.values,
    ]) {
      c.dispose();
    }
    _validadeControllers.clear();
    _quantidadeControllers.clear();
    _custoControllers.clear();
    _embalagemControllers.clear();
    _embalagemPorItem.clear();
    _itensComValorManual.clear();
  }

  TextEditingController _controllerValidade(int index) {
    return _validadeControllers.putIfAbsent(index, () {
      final validade = _itensResolvidos[index].dataValidade;
      return TextEditingController(text: validade != null ? _formatarData(validade) : '');
    });
  }

  TextEditingController _controllerQuantidade(int index) {
    return _quantidadeControllers.putIfAbsent(
      index,
      () => TextEditingController(text: _formatarQuantidade(_itensResolvidos[index].quantidade)),
    );
  }

  TextEditingController _controllerEmbalagem(int index) {
    return _embalagemControllers.putIfAbsent(
      index,
      () => TextEditingController(text: '${_embalagemPorItem[index] ?? 1}'),
    );
  }

  TextEditingController _controllerCusto(int index) {
    return _custoControllers.putIfAbsent(
      index,
      () => TextEditingController(text: ProdutoValidators.formatarMoeda(_itensResolvidos[index].custoUnitario)),
    );
  }

  /// Combina os dados fixos do item (`base`, sempre o valor original da
  /// NF-e, nunca mutado) com o que já foi resolvido pelo usuário (`atual`:
  /// produtoId vinculado, lote/validade digitados) e o fator de custo
  /// vigente — assim reaplicar um novo fator nunca perde vínculo/validade
  /// já preenchidos, e nunca acumula arredondamento de fator sobre fator.
  /// [embalagem] converte a unidade faturada pela nota (ex.: caixa com 12)
  /// na unidade vendida: quantidade × embalagem, custo ÷ embalagem — o
  /// valor total da linha não muda.
  ItemEntrada _comFator(ItemEntrada base, ItemEntrada atual, double fator, {int embalagem = 1}) {
    return ItemEntrada(
      id: atual.id,
      produtoId: atual.produtoId,
      eanNfe: base.eanNfe,
      descricaoNfe: base.descricaoNfe,
      ncm: base.ncm,
      codigoFornecedor: base.codigoFornecedor,
      quantidade: base.quantidade * embalagem,
      custoUnitario: _ehBonificacao ? 0 : base.custoUnitario * fator / embalagem,
      valorTotal: _ehBonificacao ? 0 : base.valorTotal * fator,
      numeroLote: atual.numeroLote,
      dataFabricacao: atual.dataFabricacao,
      dataValidade: atual.dataValidade,
      usoInterno: atual.usoInterno,
    );
  }

  /// Alguns fornecedores faturam a NF-e com um valor unitário diferente do
  /// custo real de aquisição — o fator (padrão vem do cadastro do
  /// fornecedor, mas pode ser ajustado aqui pra essa nota específica, ex:
  /// o fornecedor mudou o desconto nesse pedido) ajusta isso antes de
  /// gravar/comparar. Ajustar aqui vale só pra essa importação, não
  /// sobrescreve o padrão salvo no cadastro do fornecedor. Itens com
  /// quantidade/custo editados à mão ficam de fora do recálculo.
  void _marcarAlterada() => widget.alterada?.value = true;

  /// Produtos cujo custo NÃO deve virar o da nota (bonificação com valor
  /// simbólico), escolhidos no diálogo de confirmação.
  Set<String> _manterCustoAtual = {};

  void _reaplicarFator(double novoFator) {
    final nfe = _nfe;
    if (nfe == null || novoFator <= 0) return;
    _marcarAlterada();
    setState(() {
      for (var i = 0; i < _itensResolvidos.length; i++) {
        if (_itensComValorManual.contains(i)) continue;
        _itensResolvidos[i] = _comFator(nfe.itens[i], _itensResolvidos[i], novoFator, embalagem: _embalagemPorItem[i] ?? 1);
        _custoControllers[i]?.text = ProdutoValidators.formatarMoeda(_itensResolvidos[i].custoUnitario);
      }
    });
  }

  /// Tenta casar só os itens ainda pendentes — usada tanto no carregamento
  /// inicial quanto depois de cadastrar um produto novo a partir de um item
  /// pendente (não mexe nos que já foram vinculados). Código do fornecedor
  /// (`cProd`, já ensinado numa nota anterior) vem ANTES do EAN: é o único
  /// jeito de distinguir fardo de unidade quando o fornecedor fatura o fardo
  /// com o EAN da unidade (achado real 25/09, Gatozin 5x4kg), e de casar
  /// item que vem sem EAN nenhum na nota.
  void _recasarPendentes(List<Produto> produtos) {
    final idsValidos = {for (final p in produtos) if (p.id != null) p.id!};
    final produtoIdPorEan = <String, String>{
      for (final p in produtos)
        if (p.id != null && p.codigoBarras.isNotEmpty) p.codigoBarras: p.id!,
    };

    setState(() {
      _itensResolvidos = _itensResolvidos.map((item) {
        if (item.casado) return item;
        final codigo = item.codigoFornecedor?.trim() ?? '';
        final porCodigo = codigo.isNotEmpty ? _produtoIdPorCodigoFornecedor[codigo] : null;
        final produtoId = (porCodigo != null && idsValidos.contains(porCodigo))
            ? porCodigo
            : (item.eanNfe.isNotEmpty ? produtoIdPorEan[item.eanNfe] : null);
        if (produtoId != null) return item.copyWith(produtoId: produtoId, produtoIdDefinir: true);
        if (!item.usoInterno && _chavesUsoInterno.contains(item.chaveUsoInterno)) return item.copyWith(usoInterno: true);
        return item;
      }).toList();
    });
  }

  /// Vínculos "código do fornecedor → produto" já ensinados pra esse
  /// fornecedor (mesma coluna usada pela leitura de cotação em PDF, ver
  /// `ConferenciaEspelhoScreen`). Falha aqui não trava a importação — só
  /// cai pro casamento por EAN de sempre.
  Future<({Map<String, String> produtos, Map<String, int> embalagens})> _carregarCodigosFornecedor(
    String? fornecedorId,
  ) async {
    const vazio = (produtos: <String, String>{}, embalagens: <String, int>{});
    if (fornecedorId == null) return vazio;
    try {
      final vinculos = await ProdutoFornecedorRepository().listarPorFornecedor(fornecedorId);
      final comCodigo = vinculos.where((v) => (v.codigoProdutoFornecedor ?? '').trim().isNotEmpty);
      return (
        produtos: {for (final v in comCodigo) v.codigoProdutoFornecedor!.trim(): v.produtoId},
        embalagens: {
          for (final v in comCodigo)
            if ((v.unidadesPorEmbalagem ?? 1) > 1) v.codigoProdutoFornecedor!.trim(): v.unidadesPorEmbalagem!,
        },
      );
    } catch (_) {
      return vazio;
    }
  }

  Future<void> _selecionarArquivo() async {
    final resultado = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xml'],
    );
    if (resultado == null || !mounted) return;

    final arquivo = File(resultado.files.single.path!);
    final conteudo = await arquivo.readAsString();
    await _processarXml(conteudo);
  }

  /// Lê o código de barras da chave de acesso (impressa em cima de
  /// qualquer DANFE, mesmo sem XML anexo) e joga no campo — evita digitar
  /// os 44 dígitos na mão. Só extrai dígitos: o valor lido às vezes vem com
  /// espaços/formatação dependendo do leitor.
  Future<void> _lerChaveDeAcessoPorCamera() async {
    final lido = await lerCodigoDeBarras(context);
    if (lido == null || !mounted) return;
    final apenasDigitos = lido.replaceAll(RegExp(r'\D'), '');
    setState(() => _chaveAcessoController.text = apenasDigitos);
  }

  /// Busca o XML da NF-e pela chave de acesso — pensado pra fornecedor que
  /// só manda a DANFE impressa (PDF/papel), sem XML anexo (achado real:
  /// MixPet manda só PDF). Chama a edge function `buscar-nfe-por-chave`, que
  /// repassa pro serviço `nfe-sefaz-service` (Node.js, Easypanel) — consulta
  /// direta ao webservice oficial da Sefaz com o certificado digital A1 da
  /// empresa, sem depender de API paga de terceiro (a Meu Danfe foi usada
  /// antes, trocada por inconsistência de confiabilidade encontrada em uso
  /// real; n8n e a edge function sozinha também foram tentados e abandonados
  /// por bugs de infraestrutura — ver `buscar-nfe-por-chave` na edge
  /// function pro histórico completo).
  Future<void> _buscarPorChaveDeAcesso() async {
    final chave = _chaveAcessoController.text.trim();
    if (chave.length != 44) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chave de acesso precisa ter 44 dígitos.')),
      );
      return;
    }
    // Confere o dígito verificador ANTES de gastar uma chamada de verdade
    // à Sefaz — sem isso, uma chave lida errado (código de barras errado
    // perto, ex: boleto) ou digitada errada só aparecia como "não
    // encontrado", ambíguo com o caso real de nota ainda não indexada
    // (achado real 15/09).
    if (!chaveDeAcessoValida(chave)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chave de acesso inválida — confira se leu o código de barras certo ou digitou certo.')),
      );
      return;
    }

    setState(() => _processando = true);
    try {
      final resposta = await supabase.functions.invoke(
        'buscar-nfe-por-chave',
        body: {'chave': chave},
      );
      final dados = resposta.data as Map<String, dynamic>;
      if (dados['ok'] != true) {
        throw Exception(dados['mensagem'] ?? 'Erro desconhecido ao buscar a NF-e.');
      }
      await _processarXml(dados['xml'] as String);
    } catch (e) {
      if (!mounted) return;
      setState(() => _processando = false);
      // Resposta fora de 2xx (nota ainda não sincronizada, loja sem
      // certificado...) vem como FunctionException: mostra só a mensagem.
      final detalhes = e is FunctionException ? e.details : null;
      final msg = detalhes is Map && detalhes['mensagem'] != null ? detalhes['mensagem'] : e;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao buscar NF-e pela chave: $msg')),
      );
    }
  }

  Future<void> _processarXml(String conteudo) async {
    if (!mounted) return;
    setState(() => _processando = true);
    try {
      final nfe = NfeXmlParser.parse(conteudo);

      final produtoProvider = context.read<ProdutoProvider>();
      await produtoProvider.carregarProdutos();

      final fornecedorProvider = context.read<FornecedorProvider>();
      await fornecedorProvider.carregar();
      final cnpjNfe = nfe.fornecedorDetectado.cnpjCpf.replaceAll(RegExp(r'[^0-9]'), '');
      Fornecedor? fornecedorExistente;
      for (final f in fornecedorProvider.fornecedores) {
        if (cnpjNfe.isNotEmpty && f.cnpjCpf.replaceAll(RegExp(r'[^0-9]'), '') == cnpjNfe) {
          fornecedorExistente = f;
          break;
        }
      }
      final fator = fornecedorExistente?.fatorCusto ?? 1.0;
      final codigosFornecedor = await _carregarCodigosFornecedor(fornecedorExistente?.id);
      _chavesUsoInterno = await _carregarChavesUsoInterno();
      final pedidosAbertos = widget.pedidoCompra == null && fornecedorExistente?.id != null
          ? await _carregarPedidosAbertos(fornecedorExistente!.id!)
          : <PedidoCompra>[];

      if (!mounted) return;
      _limparControllers();
      _fatorController.text = _formatarFator(fator);
      setState(() {
        _nfe = nfe;
        _filtroItens = _FiltroItens.todos;
        _itensExpandidos.clear();
        _fornecedorExistente = fornecedorExistente;
        _gravarCnpjNoFornecedor = false;
        _produtoIdPorCodigoFornecedor = codigosFornecedor.produtos;
        _embalagemPorCodigoFornecedor = codigosFornecedor.embalagens;
        _pedidosAbertos = pedidosAbertos;
        // Um único pedido aberto recente é quase certamente o desta nota —
        // já vem marcado, mas visível pra trocar/desmarcar.
        final recentes = pedidosAbertos.where((pc) {
          final data = pc.dataEnvio ?? pc.dataConfirmacao ?? pc.createdAt;
          return data != null && DateTime.now().difference(data).inDays <= 20;
        }).toList();
        _pedidoEscolhido = pedidosAbertos.length == 1 && recentes.length == 1 ? recentes.first : null;
        for (var i = 0; i < nfe.itens.length; i++) {
          final embalagem = _embalagemPorCodigoFornecedor[nfe.itens[i].codigoFornecedor?.trim() ?? ''];
          if (embalagem != null) _embalagemPorItem[i] = embalagem;
        }
        _itensResolvidos = [
          for (var i = 0; i < nfe.itens.length; i++)
            _comFator(nfe.itens[i], nfe.itens[i], fator, embalagem: _embalagemPorItem[i] ?? 1),
        ];
        _processando = false;
      });
      _recasarPendentes(produtoProvider.produtos);
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() => _processando = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _processando = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Erro ao ler o XML: $e')));
    }
  }

  /// Melhor esforço: sem conseguir listar, segue a importação normal sem
  /// a pergunta do pedido.
  Future<List<PedidoCompra>> _carregarPedidosAbertos(String fornecedorId) async {
    try {
      final repo = PedidoCompraRepository();
      // Rascunho recente entra também: pedido mandado pelo WhatsApp antes
      // do envio passar a marcar "enviado" sozinho ficou como rascunho.
      final limiteRascunho = DateTime.now().subtract(const Duration(days: 20));
      final todos = [
        ...await repo.listar(status: StatusPedidoCompra.confirmado),
        ...await repo.listar(status: StatusPedidoCompra.enviado),
        ...(await repo.listar(status: StatusPedidoCompra.rascunho))
            .where((pc) => pc.itens.isNotEmpty && (pc.createdAt?.isAfter(limiteRascunho) ?? false)),
      ];
      return todos.where((pc) => pc.fornecedor.id == fornecedorId).toList()
        ..sort((a, b) => (b.createdAt ?? DateTime(2000)).compareTo(a.createdAt ?? DateTime(2000)));
    } catch (_) {
      return [];
    }
  }

  Future<void> _vincularProduto(int index) async {
    final item = _itensResolvidos[index];
    final produtoProvider = context.read<ProdutoProvider>();
    final escolhido = await showDialog<Produto>(
      context: context,
      // Sem autofocus (no campo de busca, abaixo) + sem fechar tocando
      // fora: com o teclado aberto e o diálogo fechando por barrier-dismiss
      // no mesmo frame, bate num bug conhecido do framework do Flutter
      // (assert `_dependents.isEmpty` ao desativar o Overlay/IME).
      barrierDismissible: false,
      builder: (ctx) => _BuscarProdutoDialog(produtos: produtoProvider.produtos),
    );
    if (escolhido == null || !mounted) return;

    // Outro produto já usando esse EAN (ex: a unidade, quando o item da nota
    // é o fardo faturado com o EAN dela) — copiar o código pro escolhido
    // deixaria os dois com o mesmo EAN (confunde leitor no caixa e o iFood).
    Produto? outroComEan;
    if (item.eanNfe.isNotEmpty) {
      for (final p in produtoProvider.produtos) {
        if (p.id != escolhido.id && p.codigoBarras == item.eanNfe) {
          outroComEan = p;
          break;
        }
      }
    }
    if (!mounted) return;
    final atualizarCodigo = await showDialog<bool>(
      context: context,
      builder: (ctx) => _DivergenciaDialog(item: item, produto: escolhido, outroProdutoComEan: outroComEan),
    );
    if (atualizarCodigo == null || !mounted) return;

    if (atualizarCodigo && item.eanNfe.isNotEmpty) {
      escolhido.codigoBarras = item.eanNfe;
      await produtoProvider.atualizarProduto(escolhido);
    }

    _marcarAlterada();
    setState(() {
      _itensResolvidos[index] = item.copyWith(produtoId: escolhido.id, produtoIdDefinir: true, usoInterno: false);
    });
  }

  Future<Set<String>> _carregarChavesUsoInterno() async {
    try {
      final rows = await supabase.from('itens_nfe_uso_interno').select('chave');
      return {for (final r in rows) r['chave'] as String};
    } catch (_) {
      return {};
    }
  }

  /// Fornecedores cadastrados à mão (sem CNPJ) — candidatos a serem o
  /// emitente desta nota quando o CNPJ não bateu com nenhum cadastro.
  List<Fornecedor> _fornecedoresSemCnpj() => context
      .read<FornecedorProvider>()
      .fornecedores
      .where((f) => f.ativo && f.id != null && f.cnpjCpf.replaceAll(RegExp(r'[^0-9]'), '').isEmpty)
      .toList()
    ..sort((a, b) => a.nome.toLowerCase().compareTo(b.nome.toLowerCase()));

  /// Cadastro à mão com nome parecido com o da nota ("MEGARIO" x "MEGA RIO
  /// LOGISTICA…"): compara sem espaço/acento, por conter ou pela 1ª palavra.
  Fornecedor? _fornecedorParecido(String nomeNota) {
    String junto(String t) => normalizarBusca(t).replaceAll(RegExp(r'[^a-z0-9]'), '');
    final nota = junto(nomeNota);
    final primeiraNota = normalizarBusca(nomeNota).split(RegExp(r'\s+')).first;
    for (final f in _fornecedoresSemCnpj()) {
      final cad = junto(f.nome);
      final primeiraCad = normalizarBusca(f.nome).split(RegExp(r'[\s(]+')).first;
      if (cad.length >= 4 && (nota.contains(cad) || cad.contains(nota))) return f;
      if (primeiraCad.length >= 4 && primeiraCad == primeiraNota) return f;
    }
    return null;
  }

  Future<void> _usarFornecedorCadastrado(Fornecedor f) async {
    final codigos = await _carregarCodigosFornecedor(f.id);
    final pedidos = widget.pedidoCompra == null ? await _carregarPedidosAbertos(f.id!) : <PedidoCompra>[];
    if (!mounted) return;
    setState(() {
      _fornecedorExistente = f;
      _gravarCnpjNoFornecedor = true;
      _produtoIdPorCodigoFornecedor = codigos.produtos;
      _embalagemPorCodigoFornecedor = codigos.embalagens;
      _pedidosAbertos = pedidos;
      final recentes = pedidos.where((pc) {
        final data = pc.dataEnvio ?? pc.dataConfirmacao ?? pc.createdAt;
        return data != null && DateTime.now().difference(data).inDays <= 20;
      }).toList();
      _pedidoEscolhido = pedidos.length == 1 && recentes.length == 1 ? recentes.first : null;
    });
    _recasarPendentes(context.read<ProdutoProvider>().produtos);
  }

  Future<void> _escolherFornecedorCadastrado() async {
    final opcoes = _fornecedoresSemCnpj();
    final escolhido = await showDialog<Fornecedor>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Qual fornecedor é esse?'),
        children: [
          for (final f in opcoes)
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, f), child: Text(f.nome)),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Nenhum — é um fornecedor novo', style: TextStyle(fontStyle: FontStyle.italic)),
          ),
        ],
      ),
    );
    if (escolhido != null && mounted) await _usarFornecedorCadastrado(escolhido);
  }

  /// Nota de fornecedor "novo" (CNPJ sem cadastro) quando existe cadastro
  /// feito à mão: pergunta antes de criar outro, pra não duplicar.
  Widget _avisoFornecedorTalvezCadastrado(NfeImportada nfe) {
    if (_fornecedorExistente != null && !_gravarCnpjNoFornecedor) return const SizedBox.shrink();
    if (_gravarCnpjNoFornecedor) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: AvisoBanner(
          texto: 'Usando o cadastro "${_fornecedorExistente!.nome}" — o CNPJ da nota será gravado nele.',
          tipo: TipoAviso.info,
        ),
      );
    }
    final opcoes = _fornecedoresSemCnpj();
    if (opcoes.isEmpty) return const SizedBox.shrink();
    final parecido = _fornecedorParecido(nfe.fornecedorDetectado.nome);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AvisoBanner(
            texto: parecido != null
                ? 'Esse CNPJ não está em nenhum cadastro. É o "${parecido.nome}" que você cadastrou à mão? '
                    'Usar o mesmo evita fornecedor duplicado (e acha o pedido em aberto).'
                : 'Esse CNPJ não está em nenhum cadastro. Se o fornecedor já foi cadastrado à mão, escolha ele '
                    'pra não duplicar.',
            tipo: TipoAviso.alerta,
          ),
          Wrap(
            spacing: 8,
            children: [
              if (parecido != null)
                FilledButton.tonal(
                  onPressed: () => _usarFornecedorCadastrado(parecido),
                  child: Text('Usar "${parecido.nome}"'),
                ),
              TextButton(onPressed: _escolherFornecedorCadastrado, child: const Text('Escolher cadastro')),
            ],
          ),
        ],
      ),
    );
  }

  /// Marca/desmarca o item como uso interno/bonificação (ex.: desinfetante
  /// que o distribuidor manda junto): não precisa de produto, não soma no
  /// estoque e não fica como pendente. Fica lembrado ao confirmar a nota.
  void _alternarUsoInterno(int index) {
    final item = _itensResolvidos[index];
    _marcarAlterada();
    setState(() {
      _itensResolvidos[index] = item.copyWith(usoInterno: !item.usoInterno);
    });
  }

  Future<void> _cadastrarNovoProduto(int index) async {
    final item = _itensResolvidos[index];
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CadastroProdutoScreen(
          produtoInicial: Produto(
            nome: item.descricaoNfe,
            preco: 0,
            descricao: '',
            categoria: '',
            estoqueAtual: 0,
            estoqueMinimo: 0,
            imagemUrl: '',
            codigoBarras: item.eanNfe,
            custo: item.custoUnitario,
            // NÃO preencher `empresa` (coluna `marca`) com o fornecedor: desde
            // 09/10 ela é a MARCA/linha (Golden, Premier). Achado 16/11: 14
            // produtos ficaram com marca = distribuidora (Alfa Vet, Agrolife…).
            // O vínculo com o fornecedor sai da própria nota.
            ncm: item.ncm,
          ),
        ),
      ),
    );
    if (!mounted) return;
    final produtoProvider = context.read<ProdutoProvider>();
    await produtoProvider.carregarProdutos();
    if (!mounted) return;
    _recasarPendentes(produtoProvider.produtos);
  }

  void _digitarValidade(int index, String texto) {
    final item = _itensResolvidos[index];
    final data = _parsearData(texto);
    // Só grava quando a data digitada é completa e válida — dígitos
    // parciais não mexem no item (nem apagam uma validade já preenchida).
    if (data == null) return;
    _marcarAlterada();
    _itensResolvidos[index] = item.copyWith(dataValidade: data, dataValidadeDefinir: true);
  }

  /// Usuário informou quantas unidades vêm em 1 unidade da nota (ex.: nota
  /// fatura a caixa, loja vende o sachê) — recalcula quantidade/custo a
  /// partir do valor original da nota (descarta edição manual anterior
  /// desse item, que era justamente o contorno pra isso) e, ao confirmar a
  /// importação, grava no vínculo pra próxima nota já vir convertida.
  void _definirEmbalagem(int index, String texto) {
    final nfe = _nfe;
    final unidades = int.tryParse(texto.trim());
    if (nfe == null || unidades == null || unidades < 1) return;
    _marcarAlterada();
    final fator = ProdutoValidators.parseNumero(_fatorController.text) ?? 1.0;
    setState(() {
      _embalagemPorItem[index] = unidades;
      _itensComValorManual.remove(index);
      _itensResolvidos[index] = _comFator(nfe.itens[index], _itensResolvidos[index], fator, embalagem: unidades);
      _quantidadeControllers[index]?.text = _formatarQuantidade(_itensResolvidos[index].quantidade);
      _custoControllers[index]?.text = ProdutoValidators.formatarMoeda(_itensResolvidos[index].custoUnitario);
    });
  }

  /// Recalcula `valorTotal` como quantidade × custo sempre que um dos dois
  /// é editado à mão — e marca o item como "manual" pra não ser mais
  /// sobrescrito se o fator de custo do fornecedor mudar depois.
  void _digitarQuantidadeOuCusto(int index) {
    final item = _itensResolvidos[index];
    final quantidade = ProdutoValidators.parseNumero(_controllerQuantidade(index).text);
    final custo = ProdutoValidators.parseNumero(_controllerCusto(index).text);
    if (quantidade == null || custo == null) return;
    _marcarAlterada();

    setState(() {
      _itensComValorManual.add(index);
      _itensResolvidos[index] = item.copyWith(
        quantidade: quantidade,
        custoUnitario: custo,
        valorTotal: quantidade * custo,
      );
    });
  }

  Future<void> _confirmar() async {
    final nfe = _nfe;
    if (nfe == null) return;

    final produtos = _produtosPorId;
    final pendentes = _itensResolvidos.where((i) => !i.resolvido).length;
    final vaiParaEstoque = _itensResolvidos.length - pendentes;
    final itensComCustoDivergente = _itensResolvidos.where((i) {
      if (!i.casado || i.custoUnitario <= 0) return false;
      final produto = produtos[i.produtoId];
      return produto != null && _custosDivergem(produto.custo, i.custoUnitario);
    }).toList();
    final bonificacao = _ehBonificacao ? _custosMediosBonificacao(produtos) : null;
    // Custo da nota abaixo da metade do atual: quase sempre item bonificado
    // com valor simbólico no meio de uma nota normal (achado 11/12: Champ
    // 6 sachês por R$ 3,55 baixou o custo de R$ 1,67 pra R$ 0,59 e
    // contaminou a caixa; Sheba e Nutrisco iguais). Vem marcado pra manter.
    final custoSuspeito = <String>{
      // Nota marcada como bonificação já tem o cálculo próprio (custo médio).
      if (!_ehBonificacao)
      for (final i in itensComCustoDivergente)
        if ((produtos[i.produtoId]?.custo ?? 0) > 0 && i.custoUnitario < produtos[i.produtoId]!.custo * 0.5) i.produtoId!,
    };
    _manterCustoAtual = {...custoSuspeito};

    // Vínculo produto↔fornecedor: busca de uma vez quais produtos casados já
    // têm vínculo com ESSE fornecedor, pra avisar quais serão criados agora
    // (não é só custo mudando — pode ser a 1ª compra desse produto ali).
    Set<String> jaVinculados = {};
    if (_fornecedorExistente?.id != null) {
      final vinculos = await ProdutoFornecedorRepository().listarPorFornecedor(_fornecedorExistente!.id!);
      jaVinculados = vinculos.map((v) => v.produtoId).toSet();
    }
    final novosVinculos = _itensResolvidos.where((i) => i.casado && i.custoUnitario > 0 && !jaVinculados.contains(i.produtoId)).length;

    if (!mounted) return;
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialogState) => AlertDialog(
        title: const Text('Confirmar importação'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$vaiParaEstoque item(ns) vão somar no estoque.'),
                if (pendentes > 0)
                  Text('$pendentes pendente(s) NÃO vão afetar o estoque.', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                if (novosVinculos > 0)
                  Text('$novosVinculos produto(s) serão vinculados a "${_fornecedorExistente?.nome ?? nfe.fornecedorDetectado.nome}" pela 1ª vez.'),
                if (bonificacao != null) ...[
                  const SizedBox(height: 8),
                  const Text('Nota de bonificação — os itens entram sem custo.', style: TextStyle(fontWeight: FontWeight.w600)),
                  if (bonificacao.medios.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text('${bonificacao.medios.length} produto(s) terão o custo recalculado pela média:'),
                    for (final entrada in bonificacao.medios.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '• ${produtos[entrada.key]?.nome ?? entrada.key} — ${_moeda.format(produtos[entrada.key]?.custo ?? 0)} → ${_moeda.format(entrada.value)}',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                  ],
                  if (bonificacao.semEstoquePago.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${bonificacao.semEstoquePago.length} produto(s) sem estoque pago — o custo NÃO será recalculado '
                      '(importe a nota de compra antes, se houver):',
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                    for (final id in bonificacao.semEstoquePago)
                      Text('• ${produtos[id]?.nome ?? id}', style: const TextStyle(fontSize: 13)),
                  ],
                ],
                if (itensComCustoDivergente.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  if (itensComCustoDivergente.length > custoSuspeito.length)
                    Text('${itensComCustoDivergente.length - custoSuspeito.length} produto(s) terão o custo atualizado:',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  for (final item in itensComCustoDivergente.where((i) => !custoSuspeito.contains(i.produtoId)))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '• ${produtos[item.produtoId]?.nome ?? item.produtoId} — ${_moeda.format(produtos[item.produtoId]?.custo ?? 0)} → ${_moeda.format(item.custoUnitario)}',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  if (custoSuspeito.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Parece bonificação (custo da nota abaixo da metade do atual):',
                        style: TextStyle(fontWeight: FontWeight.w600, color: Theme.of(ctx).colorScheme.error)),
                    for (final item in itensComCustoDivergente.where((i) => custoSuspeito.contains(i.produtoId)))
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _manterCustoAtual.contains(item.produtoId),
                        onChanged: (v) => setDialogState(() {
                          if (v == true) {
                            _manterCustoAtual.add(item.produtoId!);
                          } else {
                            _manterCustoAtual.remove(item.produtoId);
                          }
                        }),
                        title: Text(produtos[item.produtoId]?.nome ?? item.produtoId!, style: const TextStyle(fontSize: 13)),
                        subtitle: Text(
                          'Manter custo atual ${_moeda.format(produtos[item.produtoId]?.custo ?? 0)} '
                          '(nota: ${_moeda.format(item.custoUnitario)})',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ],
                const SizedBox(height: 8),
                if (nfe.parcelas.isNotEmpty)
                  Text('${nfe.parcelas.length} boleto(s) serão criados, totalizando ${_moeda.format(nfe.parcelas.fold<double>(0, (s, p) => s + p.valor))}.')
                else
                  const Text('Nenhum boleto será criado (nota sem parcela/duplicata).'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Revisar de novo')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirmar')),
        ],
      )),
    );
    if (confirmou != true || !mounted) return;

    await _executarImportacao(nfe, produtos);
  }

  Future<void> _executarImportacao(NfeImportada nfe, Map<String, Produto> produtos) async {
    setState(() => _processando = true);
    // Capturado antes de gravar: o loop abaixo muda `produto.custo` no
    // próprio objeto do provider, depois disso não dá mais pra comparar.
    final custoSubiu = <String, ({String nome, double antes, double depois})>{};
    if (_ehBonificacao) {
      for (final entrada in _custosMediosBonificacao(produtos).medios.entries) {
        final produto = produtos[entrada.key];
        if (produto != null && entrada.value > produto.custo && _custosDivergem(produto.custo, entrada.value)) {
          custoSubiu[entrada.key] = (nome: produto.nome, antes: produto.custo, depois: entrada.value);
        }
      }
    } else {
      for (final item in _itensResolvidos) {
        final produto = produtos[item.produtoId];
        if (produto != null && _custoSubiu(item, produto)) {
          custoSubiu[produto.id!] = (nome: produto.nome, antes: produto.custo, depois: item.custoUnitario);
        }
      }
    }
    // Fracionados (ex: Capstar 1 comprimido da caixa com 6): não vêm na
    // nota, mas o banco (trigger sincronizar_precos_fracionado_por_custo_pai)
    // recalcula o custo deles = custo da caixa ÷ fator. Sem isto, a caixa
    // aparecia em "custo subiu" e a unidade solta não (achado 11/12, Citavet).
    // Fica de fora só quem tem preço automático pela margem-alvo e não foi
    // editado à mão: esse o próprio banco já reajusta.
    final paisComCustoNovo = Map.of(custoSubiu);
    for (final filho in produtos.values) {
      final pai = paisComCustoNovo[filho.fracionadoDeId];
      final fator = filho.fatorFracionamento ?? 0;
      if (pai == null || fator <= 0 || filho.id == null || custoSubiu.containsKey(filho.id)) continue;
      final precoAutomatico = filho.margemAlvoFracionado != null && filho.preco == filho.precoCalculadoAutomatico;
      if (precoAutomatico) continue;
      final custoNovoFilho = double.parse((pai.depois / fator).toStringAsFixed(2));
      if (custoNovoFilho <= filho.custo || !_custosDivergem(filho.custo, custoNovoFilho)) continue;
      custoSubiu[filho.id!] = (nome: filho.nome, antes: filho.custo, depois: custoNovoFilho);
    }
    try {
      final empresaId = context.read<AuthProvider>().empresaId;
      if (empresaId == null) throw StateError('Empresa não identificada.');

      String? fornecedorId = _fornecedorExistente?.id;
      if (fornecedorId != null && _gravarCnpjNoFornecedor) {
        final detectado = nfe.fornecedorDetectado;
        await supabase.from('fornecedores').update({
          'cnpj_cpf': detectado.cnpjCpf,
          if (_fornecedorExistente!.telefone.trim().isEmpty && detectado.telefone.trim().isNotEmpty)
            'telefone': detectado.telefone,
        }).eq('id', fornecedorId);
      }
      if (fornecedorId == null && nfe.fornecedorDetectado.cnpjCpf.isNotEmpty) {
        final novo = await context.read<FornecedorProvider>().adicionar(nfe.fornecedorDetectado);
        fornecedorId = novo.id;
      }

      // Custo não informado pela nota (<=0) nunca sobrescreve o cadastro —
      // evita zerar o custo real por causa de nota mal preenchida. Só
      // atualiza quando realmente mudou, pra não gerar histórico à toa.
      if (_ehBonificacao) {
        // Bonificação: custo da nota é só fiscal — o custo do produto vira
        // a média entre o estoque pago e as unidades grátis.
        final medios = _custosMediosBonificacao(produtos).medios;
        for (final entrada in medios.entries) {
          final produto = produtos[entrada.key];
          if (produto == null || !_custosDivergem(produto.custo, entrada.value)) continue;
          produto.custo = entrada.value;
          await context.read<ProdutoProvider>().atualizarProduto(produto);
        }
      } else {
        for (final item in _itensResolvidos) {
          if (!item.casado || item.custoUnitario <= 0) continue;
          if (_manterCustoAtual.contains(item.produtoId)) continue;
          final produto = produtos[item.produtoId];
          if (produto == null || !_custosDivergem(produto.custo, item.custoUnitario)) continue;
          produto.custo = item.custoUnitario;
          await context.read<ProdutoProvider>().atualizarProduto(produto);
        }
      }

      // Toda NF-e importada já traz produto+fornecedor+custo casados — usa
      // isso pra manter "Fornecedores deste produto" sempre atualizado
      // sozinho, sem depender de cadastro manual (ver memória do projeto
      // sobre essa feature).
      if (fornecedorId != null) {
        final produtoFornecedorRepo = ProdutoFornecedorRepository();
        for (final item in _itensResolvidos) {
          if (!item.casado || item.custoUnitario <= 0) continue;
          // Bonificação mantida: o custo do fornecedor (usado na sugestão de
          // compra) também não pode virar o valor simbólico da nota.
          final manter = _manterCustoAtual.contains(item.produtoId);
          await produtoFornecedorRepo.vincularDeEntrada(
            produtoId: item.produtoId!,
            fornecedorId: fornecedorId,
            empresaId: empresaId,
            custoUnitario: manter ? (produtos[item.produtoId]?.custo ?? item.custoUnitario) : item.custoUnitario,
          );
        }

        // Ensina "código do fornecedor → produto" com o vínculo que o
        // usuário confirmou nesta nota (automático ou manual) — a próxima
        // nota desse fornecedor casa sozinha, mesmo sem EAN ou com o EAN da
        // unidade num fardo. Só grava quando mudou; `vincularCodigoFornecedor`
        // também tira o código de outro produto que estivesse com ele (é
        // assim que um vínculo errado se corrige: trocando na próxima nota).
        for (final item in _itensResolvidos) {
          final codigo = item.codigoFornecedor?.trim() ?? '';
          if (!item.casado || codigo.isEmpty) continue;
          if (_produtoIdPorCodigoFornecedor[codigo] == item.produtoId) continue;
          await produtoFornecedorRepo.vincularCodigoFornecedor(
            produtoId: item.produtoId!,
            fornecedorId: fornecedorId,
            empresaId: empresaId,
            codigo: codigo,
            // Bonificação vem com custo 0 — vínculo novo nasce com o custo
            // do cadastro, não zerado (a sugestão de compra usa esse custo).
            custoUnitarioFallback: item.custoUnitario > 0 && !_manterCustoAtual.contains(item.produtoId)
                ? item.custoUnitario
                : (produtos[item.produtoId]?.custo ?? 0),
          );
        }

        // Embalagem (caixa → unidade) só vale casada pelo código do
        // fornecedor: é ele que identifica "essa linha da nota é a caixa".
        for (var i = 0; i < _itensResolvidos.length; i++) {
          final item = _itensResolvidos[i];
          final codigo = item.codigoFornecedor?.trim() ?? '';
          if (!item.casado || codigo.isEmpty) continue;
          final embalagem = _embalagemPorItem[i] ?? 1;
          final jaEnsinada = _produtoIdPorCodigoFornecedor[codigo] == item.produtoId
              ? (_embalagemPorCodigoFornecedor[codigo] ?? 1)
              : 1;
          if (embalagem == jaEnsinada) continue;
          await produtoFornecedorRepo.definirUnidadesPorEmbalagem(
            produtoId: item.produtoId!,
            fornecedorId: fornecedorId,
            unidades: embalagem,
          );
        }
      }

      await context.read<EntradaProvider>().importarNfe(
            nfe: nfe,
            itensResolvidos: _itensResolvidos,
            fornecedorId: fornecedorId,
            pedidoCompraId: _pedidoDaNota?.id,
            criadoPor: context.read<AuthProvider>().usuarioAtual?.id,
          );

      // Uso interno/bonificação: lembra pra próxima nota já vir marcada.
      final usoInterno = _itensResolvidos.where((i) => i.usoInterno && !i.casado).toList();
      if (usoInterno.isNotEmpty) {
        try {
          await supabase.from('itens_nfe_uso_interno').upsert(
            [for (final i in usoInterno) {'empresa_id': empresaId, 'chave': i.chaveUsoInterno, 'descricao': i.descricaoNfe}],
            onConflict: 'empresa_id,chave',
            ignoreDuplicates: true,
          );
        } catch (_) {
          // Só memória pra próxima nota — não trava a entrada.
        }
      }

      // "quantidade_recebida" no pedido nunca era gravada por nenhum dos 2
      // caminhos de dar entrada — casamento aqui é por produto_id (mesmo
      // critério de "casado" já usado pra vincular custo acima), já que a
      // NF-e não sabe de qual linha do pedido cada item veio.
      final pedidoDaNota = _pedidoDaNota;
      if (pedidoDaNota != null) {
        final pedidoRepo = PedidoCompraRepository();
        for (final pedidoItem in pedidoDaNota.itens) {
          if (pedidoItem.id == null) continue;
          final produtoIdReal = pedidoItem.produtoSubstitutoId ?? pedidoItem.produtoId;
          for (final resolvido in _itensResolvidos) {
            if (resolvido.casado && resolvido.produtoId == produtoIdReal) {
              await pedidoRepo.atualizarItem(pedidoItem.copyWith(quantidadeRecebida: resolvido.quantidade.round()));
              break;
            }
          }
        }
      }

      if (pedidoDaNota?.id != null) {
        await context.read<PedidoCompraProvider>().marcarComoRecebido(pedidoDaNota!.id!);
      }

      if (!mounted) return;
      final pendentes = _itensResolvidos.where((i) => !i.resolvido).length;
      final temBoletos = nfe.parcelas.isNotEmpty;

      final navigator = Navigator.of(context);
      final messenger = ScaffoldMessenger.of(context);

      // Custo subiu e o preço de venda ficou igual = margem caiu sem ninguém
      // ver. Pergunta aqui, no momento em que a informação está fresca, e
      // leva direto pro "Revisar preço" só com esses produtos.
      final revisarPrecos = custoSubiu.isNotEmpty && await _perguntarRevisaoPrecos(custoSubiu.values.toList());
      if (!mounted) return;
      void abrirRevisaoPrecos() => navigator.push(MaterialPageRoute(
            builder: (_) => AnaliseProdutosScreen(produtosRevisarPreco: custoSubiu.keys.toSet()),
          ));

      // Aberta a partir de um pedido de compra: já dá entrada e marca
      // recebido, então volta direto pro detalhe do pedido em vez de
      // ficar nessa tela pronta pra importar outra nota.
      if (widget.pedidoCompra != null) {
        navigator.pop();
        messenger.showSnackBar(SnackBar(
          content: Text('Pedido #${widget.pedidoCompra!.numeroSequencial ?? ''} recebido — estoque atualizado.'),
        ));
        if (revisarPrecos) abrirRevisaoPrecos();
        return;
      }

      final avisoImportada = SnackBar(
        content: Text(
          'Nota importada: ${_itensResolvidos.length - pendentes} item(ns) somado(s) ao estoque'
          '${pedidoDaNota != null ? ', pedido #${pedidoDaNota.numeroSequencial ?? ''} fechado' : ''}'
          '${temBoletos ? ', ${nfe.parcelas.length} boleto(s) criado(s)' : ''}'
          '${pendentes > 0 ? ', $pendentes sem produto cadastrado (não afetaram estoque)' : ''}.',
        ),
        action: temBoletos
            ? SnackBarAction(
                label: 'Ver boletos',
                onPressed: () => navigator.push(MaterialPageRoute(builder: (_) => const DespesasScreen())),
              )
            : null,
        duration: const Duration(seconds: 6),
      );

      // Embutida ao lado da lista (PC): avisa quem embute, que recarrega a lista.
      if (widget.embutida) {
        widget.alterada?.value = false;
        messenger.showSnackBar(avisoImportada);
        widget.onConcluida?.call();
        if (revisarPrecos) abrirRevisaoPrecos();
        return;
      }

      // Aberta a partir de uma nota de "Chegou da Sefaz": volta pra lista.
      if (widget.xmlInicial != null) {
        navigator.pop(true);
        messenger.showSnackBar(avisoImportada);
        if (revisarPrecos) abrirRevisaoPrecos();
        return;
      }

      messenger.showSnackBar(avisoImportada);
      _limparControllers();
      setState(() {
        _nfe = null;
        _itensResolvidos = [];
        _fornecedorExistente = null;
        _pedidosAbertos = [];
        _pedidoEscolhido = null;
        _processando = false;
      });
      _carregarContagemPendentes();
      if (revisarPrecos) abrirRevisaoPrecos();
    } catch (e) {
      if (!mounted) return;
      setState(() => _processando = false);
      final mensagem = e.toString().contains('entradas_empresa_chave_unica')
          ? 'Essa nota fiscal já foi importada antes.'
          : 'Erro ao importar: $e';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(mensagem)));
    }
  }

  @override
  Widget build(BuildContext context) {
    // PC (janela larga): conferência em tabela, uma linha por item, com os
    // mesmos campos e regras da versão em cartões (ver `_previaPc`).
    final largo = MediaQuery.sizeOf(context).width >= 1200;
    if (largo && (widget.embutida || _temPreVia)) {
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
            if (!_processando && _temPreVia) _confirmar();
          },
        },
        child: Scaffold(
          appBar: widget.embutida
              ? null
              : AppBar(
                  title: Text(widget.pedidoCompra != null
                      ? 'Receber Pedido #${widget.pedidoCompra!.numeroSequencial ?? ''}'
                      : 'Importar Nota Fiscal'),
                ),
          body: _processando
              ? const Center(child: CircularProgressIndicator())
              : _temPreVia
                  ? _previaPc(context)
                  : _estadoInicial(context),
          bottomNavigationBar: !_processando && _temPreVia ? _barraConfirmarPc(context) : null,
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.pedidoCompra != null
              ? 'Receber Pedido #${widget.pedidoCompra!.numeroSequencial ?? ''}'
              : 'Importar Nota Fiscal',
        ),
      ),
      body: _processando
          ? const Center(child: CircularProgressIndicator())
          : _temPreVia
              ? _prevoia(context)
              : _estadoInicial(context),
      bottomNavigationBar: !_processando && _temPreVia ? _barraConfirmar(context) : null,
    );
  }

  Widget _estadoInicial(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.pedidoCompra != null) ...[
              _bannerPedidoVinculado(context),
              const SizedBox(height: 24),
            ],
            Icon(Icons.description_outlined, size: 56, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              'Selecione o XML da NF-e do fornecedor pra dar entrada nos produtos e gerar os boletos automaticamente.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 24),
            if (_pendentesCount != null && _pendentesCount! > 0) ...[
              FilledButton.tonalIcon(
                onPressed: _abrirNotasPendentes,
                icon: const Icon(Icons.inbox_outlined),
                label: Text('Notas pendentes de entrada ($_pendentesCount)'),
              ),
              const SizedBox(height: 8),
              Text(
                'Já baixadas da Sefaz automaticamente — escolha uma pra dar entrada sem escanear de novo.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
              ),
              const SizedBox(height: 20),
            ],
            FilledButton.icon(
              onPressed: _selecionarArquivo,
              icon: const Icon(Icons.upload_file),
              label: const Text('Selecionar XML'),
            ),
            const SizedBox(height: 24),
            Row(children: const [
              Expanded(child: Divider()),
              Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('ou')),
              Expanded(child: Divider()),
            ]),
            const SizedBox(height: 16),
            Text(
              'Fornecedor só mandou a nota impressa (DANFE)? Busque pela chave de acesso — '
              'os 44 dígitos que ficam em cima de qualquer DANFE, com um código de barras junto.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _chaveAcessoController,
              keyboardType: TextInputType.number,
              maxLength: 44,
              textAlign: TextAlign.center,
              inputFormatters: [DigitosInputFormatter()],
              decoration: InputDecoration(
                labelText: 'Chave de acesso (44 dígitos)',
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: 'Ler código de barras',
                  icon: const Icon(Icons.qr_code_scanner),
                  onPressed: _lerChaveDeAcessoPorCamera,
                ),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _buscarPorChaveDeAcesso,
              icon: const Icon(Icons.search),
              label: const Text('Buscar e importar'),
            ),
          ],
        ),
      ),
    );
  }

  /// Aviso de que essa importação vai fechar o pedido de compra — e, se o
  /// fornecedor da NF-e já foi identificado, confere se bate com o do
  /// pedido (sem bloquear, só avisando — a NF-e mandada pode legitimamente
  /// vir de uma razão social/filial ligeiramente diferente).
  Widget _cardEscolherPedido(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final dataCurta = DateFormat('dd/MM');

    Widget opcao({required PedidoCompra? pedido, required String titulo, String? subtitulo}) {
      final marcado = _pedidoEscolhido?.id == pedido?.id;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        leading: Icon(marcado ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: colorScheme.primary),
        title: Text(titulo),
        subtitle: subtitulo != null ? Text(subtitulo) : null,
        onTap: () => setState(() => _pedidoEscolhido = pedido),
      );
    }

    return Card(
      color: colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Essa nota é de um pedido de compra?',
              style: TextStyle(fontWeight: FontWeight.bold, color: colorScheme.onSecondaryContainer),
            ),
            Text(
              'Ligar fecha o pedido, para de contar como "a caminho" na sugestão e mede o prazo de entrega.',
              style: TextStyle(fontSize: 12, color: colorScheme.onSecondaryContainer),
            ),
            for (final pc in _pedidosAbertos)
              opcao(
                pedido: pc,
                titulo: 'Pedido #${pc.numeroSequencial ?? ''} — ${pc.status.label}',
                subtitulo: [
                  if ((pc.dataEnvio ?? pc.dataConfirmacao ?? pc.createdAt) != null)
                    'de ${dataCurta.format((pc.dataEnvio ?? pc.dataConfirmacao ?? pc.createdAt)!.toLocal())}',
                  '${pc.itens.length} itens',
                  'R\$ ${(pc.valorTotalConfirmado ?? pc.valorTotal).toStringAsFixed(2)}',
                ].join(' · '),
              ),
            opcao(pedido: null, titulo: 'Não é de nenhum pedido'),
          ],
        ),
      ),
    );
  }

  Widget _bannerPedidoVinculado(BuildContext context) {
    final pedido = widget.pedidoCompra!;
    final colorScheme = Theme.of(context).colorScheme;
    final divergeDoFornecedor =
        _fornecedorExistente != null && _fornecedorExistente!.id != pedido.fornecedor.id;

    return Card(
      color: divergeDoFornecedor ? colorScheme.errorContainer : colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Recebendo o Pedido de Compra #${pedido.numeroSequencial ?? ''} — ${pedido.fornecedor.nome}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: divergeDoFornecedor ? colorScheme.onErrorContainer : colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              divergeDoFornecedor
                  ? 'Atenção: essa NF-e é de "${_fornecedorExistente!.nome}", diferente do fornecedor do pedido. Confira se é o XML certo antes de confirmar.'
                  : 'Ao confirmar, o estoque é atualizado e o pedido marcado como recebido. Não use "Importar Nota Fiscal" separadamente pra essa mesma entrega — duplicaria o estoque.',
              style: TextStyle(
                fontSize: 12,
                color: divergeDoFornecedor ? colorScheme.onErrorContainer : colorScheme.onPrimaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _prevoia(BuildContext context) {
    final nfe = _nfe!;
    final colorScheme = Theme.of(context).colorScheme;
    final produtos = _produtosPorId;

    final semEstoquePago =
        _ehBonificacao ? _custosMediosBonificacao(produtos).semEstoquePago : const <String>{};

    final indicesVinculo = <int>[];
    final indicesProntos = <int>[];
    final indicesCustoMaior = <int>{};
    for (var i = 0; i < _itensResolvidos.length; i++) {
      final item = _itensResolvidos[i];
      (item.resolvido ? indicesProntos : indicesVinculo).add(i);
      if (_custoSubiu(item, produtos[item.produtoId])) indicesCustoMaior.add(i);
    }
    // Filtro cujo chip sumiu (resolveu o último item sem vínculo, por
    // exemplo) volta pra "Todos" em vez de deixar a lista vazia.
    var filtro = _filtroItens;
    if ((filtro == _FiltroItens.vinculo && indicesVinculo.isEmpty) ||
        (filtro == _FiltroItens.custoMaior && indicesCustoMaior.isEmpty)) {
      filtro = _FiltroItens.todos;
    }
    bool passaFiltro(int i) => switch (filtro) {
          _FiltroItens.todos => true,
          _FiltroItens.vinculo => !_itensResolvidos[i].resolvido,
          _FiltroItens.custoMaior => indicesCustoMaior.contains(i),
          _FiltroItens.prontos => _itensResolvidos[i].resolvido,
        };
    final vinculoVisiveis = indicesVinculo.where(passaFiltro).toList();
    final prontosVisiveis = indicesProntos.where(passaFiltro).toList();

    // Pronto e sem nada a conferir fica numa linha compacta (toca pra
    // abrir); o resto aparece inteiro, com os campos de edição.
    Widget item(int i) {
      final resolvido = _itensResolvidos[i];
      final produto = produtos[resolvido.produtoId];
      final precisaAtencao = !resolvido.resolvido ||
          (produto == null && !resolvido.usoInterno) ||
          indicesCustoMaior.contains(i) ||
          (_embalagemPorItem[i] ?? 1) > 1 ||
          semEstoquePago.contains(resolvido.produtoId);
      if (precisaAtencao) return _itemCard(context, i, produto);
      if (_itensExpandidos.contains(i)) {
        return _itemCard(context, i, produto, onRecolher: () => setState(() => _itensExpandidos.remove(i)));
      }
      return _itemCompacto(context, i, produto);
    }

    Widget chip(_FiltroItens valor, String rotulo, {Color? cor}) => ChoiceChip(
          label: Text(rotulo, style: cor != null && filtro != valor ? TextStyle(color: cor) : null),
          selected: filtro == valor,
          onSelected: (_) => setState(() => _filtroItens = valor),
        );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.pedidoCompra != null) ...[
          _bannerPedidoVinculado(context),
          const SizedBox(height: 16),
        ] else if (_pedidosAbertos.isNotEmpty) ...[
          _cardEscolherPedido(context),
          const SizedBox(height: 16),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('NF ${nfe.numero ?? "?"} / série ${nfe.serie ?? "?"}',
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                          if (nfe.dataEmissao != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text('Emitida em ${_data.format(nfe.dataEmissao!)}',
                                  style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 13)),
                            ),
                        ],
                      ),
                    ),
                    Text(_moeda.format(nfe.valorTotalNota),
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const Divider(height: 24),
                Text(
                  _fornecedorExistente != null
                      ? 'Fornecedor: ${_fornecedorExistente!.nome}'
                      : 'Fornecedor: ${nfe.fornecedorDetectado.nome} (novo, será cadastrado)',
                ),
                _avisoFornecedorTalvezCadastrado(nfe),
                const SizedBox(height: 12),
                if (_ehBonificacao)
                  const AvisoBanner(
                    texto: 'Nota de bonificação: os itens entram no estoque sem custo e nenhum boleto é criado. '
                        'O custo de cada produto vira a média com o estoque já pago — importe antes a nota de compra, se houver.',
                    tipo: TipoAviso.info,
                  )
                else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 110,
                      child: TextFormField(
                        controller: _fatorController,
                        decoration: const InputDecoration(labelText: 'Fator de custo', isDense: true),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [DecimalInputFormatter()],
                        onChanged: (texto) {
                          final valor = ProdutoValidators.parseNumero(texto);
                          if (valor != null && valor > 0) _reaplicarFator(valor);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Ajusta o custo unitário dos itens abaixo (não muda o valor dos boletos). '
                        'Vale só pra essa nota — pra mudar o padrão do fornecedor, edite em Fornecedores.',
                        style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('Itens da nota', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            chip(_FiltroItens.todos, 'Todos (${_itensResolvidos.length})'),
            if (indicesVinculo.isNotEmpty)
              chip(_FiltroItens.vinculo, 'Precisam de vínculo (${indicesVinculo.length})', cor: colorScheme.error),
            if (indicesCustoMaior.isNotEmpty) chip(_FiltroItens.custoMaior, 'Custo maior (${indicesCustoMaior.length})'),
            chip(_FiltroItens.prontos, 'Prontos (${indicesProntos.length})'),
          ],
        ),
        const SizedBox(height: 12),
        if (vinculoVisiveis.isNotEmpty) ...[
          Row(
            children: [
              Icon(Icons.error_outline, size: 18, color: colorScheme.error),
              const SizedBox(width: 6),
              Text('Precisam de vínculo (${vinculoVisiveis.length})',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(color: colorScheme.error)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Sem produto cadastrado com esse código — vincule a um produto existente ou cadastre um novo. Não vão somar no estoque até serem resolvidos.',
            style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          for (final i in vinculoVisiveis) item(i),
          const SizedBox(height: 16),
        ],
        if (prontosVisiveis.isNotEmpty) ...[
          Text('Prontos (${prontosVisiveis.length})', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(
            'Os que não precisam de conferência ficam resumidos — toque pra editar quantidade, custo ou validade.',
            style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          for (final i in prontosVisiveis) item(i),
        ],
        const SizedBox(height: 12),
        Text('Boletos (${nfe.parcelas.length})', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (nfe.parcelas.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text('Nenhuma parcela/duplicata encontrada na nota — nenhuma despesa será criada.',
                style: TextStyle(color: colorScheme.onSurfaceVariant)),
          )
        else
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < nfe.parcelas.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.receipt_long_outlined),
                    title: Text('Parcela ${nfe.parcelas[i].numero}/${nfe.parcelas.length}'),
                    subtitle: Text('Vence em ${_data.format(nfe.parcelas[i].vencimento)}'),
                    trailing: Text(_moeda.format(nfe.parcelas[i].valor)),
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: 16),
      ],
    );
  }

  void _cancelarPrevia() {
    if (widget.embutida) {
      widget.alterada?.value = false;
      widget.onCancelar?.call();
      return;
    }
    // Veio de uma nota da lista "Chegou da Sefaz": cancelar volta pra lá.
    if (widget.xmlInicial != null) {
      Navigator.pop(context);
      return;
    }
    _limparControllers();
    setState(() {
      _nfe = null;
      _itensResolvidos = [];
      _fornecedorExistente = null;
      _pedidosAbertos = [];
      _pedidoEscolhido = null;
    });
  }

  /// Fica fixa embaixo da conferência — antes o "Confirmar" só aparecia
  /// depois de rolar a nota inteira.
  Widget _barraConfirmar(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final total = _itensResolvidos.length;
    final semVinculo = _itensResolvidos.where((i) => !i.resolvido).length;
    return Material(
      elevation: 8,
      color: colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                semVinculo > 0
                    ? '$semVinculo de $total itens sem vínculo — não vão somar no estoque'
                    : '$total ${total == 1 ? 'item pronto' : 'itens prontos'} para dar entrada',
                style: TextStyle(fontSize: 12.5, color: semVinculo > 0 ? colorScheme.error : colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(onPressed: _cancelarPrevia, child: const Text('Cancelar')),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: _confirmar,
                      child: Text('Confirmar · ${_moeda.format(_nfe?.valorTotalNota ?? 0)}'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool> _perguntarRevisaoPrecos(List<({String nome, double antes, double depois})> produtos) async {
    const maximoListado = 6;
    final resposta = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(produtos.length == 1
            ? '1 produto ficou mais caro'
            : '${produtos.length} produtos ficaram mais caros'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('O preço de venda continua o mesmo, então a margem desses produtos caiu.'),
              const SizedBox(height: 8),
              for (final p in produtos.take(maximoListado))
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    '• ${p.nome} — ${_moeda.format(p.antes)} → ${_moeda.format(p.depois)}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              if (produtos.length > maximoListado)
                Text('e mais ${produtos.length - maximoListado}', style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Depois')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Revisar preços')),
        ],
      ),
    );
    return resposta ?? false;
  }

  bool _custoSubiu(ItemEntrada item, Produto? produto) =>
      !_ehBonificacao &&
      item.casado &&
      produto != null &&
      item.custoUnitario > 0 &&
      _custosDivergem(produto.custo, item.custoUnitario) &&
      item.custoUnitario > produto.custo;


  // ───────────────────────── PC: conferência em tabela ─────────────────────────
  //
  // Mesmos campos (controllers), mesmas funções (_digitarQuantidadeOuCusto,
  // _definirEmbalagem, _digitarValidade, _vincularProduto, _cadastrarNovoProduto,
  // _reaplicarFator, _confirmar) e mesmos avisos da versão em cartões — só o
  // desenho muda. A coluna Margem é só informativa (preço de venda atual).

  Widget _previaPc(BuildContext context) {
    final nfe = _nfe!;
    final cores = Theme.of(context).colorScheme;
    final produtos = _produtosPorId;
    final bonificacao = _ehBonificacao ? _custosMediosBonificacao(produtos) : null;

    final indicesVinculo = <int>[];
    final indicesCustoMaior = <int>{};
    for (var i = 0; i < _itensResolvidos.length; i++) {
      final item = _itensResolvidos[i];
      if (!item.resolvido) indicesVinculo.add(i);
      if (_custoSubiu(item, produtos[item.produtoId])) indicesCustoMaior.add(i);
    }
    var filtro = _filtroItens;
    if ((filtro == _FiltroItens.vinculo && indicesVinculo.isEmpty) ||
        (filtro == _FiltroItens.custoMaior && indicesCustoMaior.isEmpty)) {
      filtro = _FiltroItens.todos;
    }
    bool passa(int i) => switch (filtro) {
          _FiltroItens.todos => true,
          _FiltroItens.vinculo => !_itensResolvidos[i].resolvido,
          _FiltroItens.custoMaior => indicesCustoMaior.contains(i),
          _FiltroItens.prontos => _itensResolvidos[i].resolvido,
        };
    final visiveis = <int>[for (var i = 0; i < _itensResolvidos.length; i++) if (passa(i)) i];
    // Sem vínculo primeiro (é o que trava o estoque), depois a ordem da nota.
    visiveis.sort((a, b) {
      final x = (_itensResolvidos[a].resolvido ? 1 : 0).compareTo(_itensResolvidos[b].resolvido ? 1 : 0);
      return x != 0 ? x : a.compareTo(b);
    });

    Widget chip(_FiltroItens valor, String rotulo, {Color? cor}) => ChoiceChip(
          label: Text(rotulo, style: cor != null && filtro != valor ? TextStyle(color: cor) : null),
          selected: filtro == valor,
          showCheckmark: false,
          onSelected: (_) => setState(() => _filtroItens = valor),
        );

    return LayoutBuilder(builder: (context, limites) {
      final compacto = limites.maxWidth < 1000;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'NF ${nfe.numero ?? "?"} / série ${nfe.serie ?? "?"} · '
                            '${_fornecedorExistente?.nome ?? nfe.fornecedorDetectado.nome}',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                          ),
                          if (_pedidoDaNota != null)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                              decoration: BoxDecoration(
                                color: cores.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text('Pedido #${_pedidoDaNota!.numeroSequencial ?? ''}',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cores.primary)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (nfe.dataEmissao != null) 'Emitida em ${_data.format(nfe.dataEmissao!)}',
                          _fornecedorExistente != null ? 'fornecedor já cadastrado' : 'fornecedor novo, será cadastrado',
                          '${_itensResolvidos.length} ${_itensResolvidos.length == 1 ? 'item' : 'itens'}',
                        ].join(' · '),
                        style: TextStyle(fontSize: 13, color: cores.onSurfaceVariant),
                      ),
                      _avisoFornecedorTalvezCadastrado(nfe),
                    ],
                  ),
                ),
                if (!_ehBonificacao) ...[
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 150,
                    child: Tooltip(
                      message: 'Ajusta o custo unitário dos itens (não muda o valor dos boletos). '
                          'Vale só pra essa nota — o padrão do fornecedor fica em Fornecedores.',
                      child: TextFormField(
                        controller: _fatorController,
                        decoration: const InputDecoration(labelText: 'Fator de custo', isDense: true),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [DecimalInputFormatter()],
                        onChanged: (texto) {
                          final valor = ProdutoValidators.parseNumero(texto);
                          if (valor != null && valor > 0) _reaplicarFator(valor);
                        },
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('Total da nota', style: TextStyle(fontSize: 12, color: cores.onSurfaceVariant)),
                    Text(_moeda.format(nfe.valorTotalNota),
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  ],
                ),
              ],
            ),
          ),
          if (widget.pedidoCompra != null)
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: _bannerPedidoVinculado(context))
          else if (_pedidosAbertos.isNotEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: _cardEscolherPedido(context)),
          if (_ehBonificacao)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: AvisoBanner(
                texto: 'Nota de bonificação: os itens entram no estoque sem custo e nenhum boleto é criado. '
                    'O custo de cada produto vira a média com o estoque já pago — importe antes a nota de compra, se houver.',
                tipo: TipoAviso.info,
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                chip(_FiltroItens.todos, 'Todos (${_itensResolvidos.length})'),
                if (indicesVinculo.isNotEmpty)
                  chip(_FiltroItens.vinculo, 'Precisam de vínculo (${indicesVinculo.length})', cor: cores.error),
                if (indicesCustoMaior.isNotEmpty)
                  chip(_FiltroItens.custoMaior, 'Custo maior (${indicesCustoMaior.length})'),
                chip(_FiltroItens.prontos, 'Prontos (${_itensResolvidos.length - indicesVinculo.length})'),
              ],
            ),
          ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                border: Border.all(color: cores.outlineVariant),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                children: [
                  Container(
                    color: cores.surfaceContainer,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: _linhaPc(
                      compacto: compacto,
                      icone: const SizedBox(),
                      nota: _cabPc(cores, 'Item na nota'),
                      produto: _cabPc(cores, 'Produto no sistema'),
                      qtd: _cabPc(cores, 'Qtd', direita: true),
                      cx: _cabPc(cores, 'Un/cx', direita: true),
                      custo: _cabPc(cores, 'Custo un.'),
                      margem: _cabPc(cores, 'Margem'),
                      validade: _cabPc(cores, 'Validade'),
                      total: _cabPc(cores, 'Total', direita: true),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: visiveis.isEmpty
                        ? Center(child: Text('Nenhum item nesse filtro.', style: TextStyle(color: cores.onSurfaceVariant)))
                        : ListView.builder(
                            itemCount: visiveis.length,
                            itemBuilder: (_, pos) =>
                                _linhaItemPc(context, visiveis, pos, produtos, bonificacao, indicesCustoMaior, compacto),
                          ),
                  ),
                  const Divider(height: 1),
                  Container(
                    width: double.infinity,
                    color: cores.surfaceContainer,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    child: Wrap(
                      spacing: 18,
                      runSpacing: 4,
                      children: [
                        Text('Boletos (${nfe.parcelas.length})',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                        if (nfe.parcelas.isEmpty)
                          Text(
                            _ehBonificacao
                                ? 'Bonificação: nenhum boleto é criado.'
                                : 'Nenhuma parcela/duplicata na nota — nenhuma despesa será criada.',
                            style: TextStyle(fontSize: 12.5, color: cores.onSurfaceVariant),
                          ),
                        for (var i = 0; i < nfe.parcelas.length; i++)
                          Text(
                            '${nfe.parcelas[i].numero}/${nfe.parcelas.length} · vence ${_data.format(nfe.parcelas[i].vencimento)} · '
                            '${_moeda.format(nfe.parcelas[i].valor)}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
      );
    });
  }

  Widget _cabPc(ColorScheme cores, String texto, {bool direita = false}) => Text(
        texto.toUpperCase(),
        textAlign: direita ? TextAlign.right : TextAlign.left,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 10.5, letterSpacing: 0.5, fontWeight: FontWeight.w700, color: cores.onSurfaceVariant),
      );

  Widget _linhaPc({
    required bool compacto,
    required Widget icone,
    required Widget nota,
    required Widget produto,
    required Widget qtd,
    required Widget cx,
    required Widget custo,
    required Widget margem,
    required Widget validade,
    required Widget total,
  }) {
    const gap = SizedBox(width: 10);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(width: 22, child: icone),
        gap,
        Expanded(flex: 5, child: nota),
        gap,
        Expanded(flex: 5, child: produto),
        gap,
        SizedBox(width: compacto ? 54 : 62, child: qtd),
        gap,
        SizedBox(width: compacto ? 44 : 56, child: cx),
        gap,
        SizedBox(width: compacto ? 104 : 132, child: custo),
        // Estreito: a margem vai pra linha de baixo do custo.
        if (!compacto) ...[gap, SizedBox(width: 104, child: margem)],
        gap,
        SizedBox(width: compacto ? 98 : 108, child: validade),
        gap,
        SizedBox(width: compacto ? 78 : 86, child: total),
      ],
    );
  }

  String _pct(double v) => '${(v * 100).toStringAsFixed(1).replaceAll('.', ',')}%';

  Widget _campoPc({
    required TextEditingController controller,
    required FocusNode foco,
    required VoidCallback proximo,
    required ValueChanged<String> onChanged,
    List<TextInputFormatter>? formatos,
    bool habilitado = true,
    String? dica,
    TextAlign alinhamento = TextAlign.right,
    TextStyle? estilo,
  }) {
    return TextFormField(
      controller: controller,
      focusNode: foco,
      enabled: habilitado,
      textAlign: alinhamento,
      style: (estilo ?? const TextStyle()).copyWith(fontSize: 13),
      inputFormatters: formatos,
      decoration: InputDecoration(
        isDense: true,
        hintText: dica,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
      ),
      onChanged: onChanged,
      onFieldSubmitted: (_) => proximo(),
    );
  }

  Widget _linhaItemPc(
    BuildContext context,
    List<int> visiveis,
    int posicao,
    Map<String, Produto> produtos,
    ({Map<String, double> medios, Set<String> semEstoquePago})? bonificacao,
    Set<int> indicesCustoMaior,
    bool compacto,
  ) {
    final cores = Theme.of(context).colorScheme;
    final i = visiveis[posicao];
    final item = _itensResolvidos[i];
    final produto = item.casado ? produtos[item.produtoId] : null;
    final semVinculo = !item.resolvido;
    final custoMaior = indicesCustoMaior.contains(i);
    final embalagem = _embalagemPorItem[i] ?? 1;
    final laranja = Colors.orange.shade800;
    final apagado = TextStyle(fontSize: 11.5, color: cores.onSurfaceVariant);

    // Enter desce pra mesma coluna na próxima linha visível.
    void descer(String coluna) {
      if (posicao + 1 < visiveis.length) _focoPc(coluna, visiveis[posicao + 1]).requestFocus();
    }

    // Custo: o que vale + o "antes" quando muda (mesmos avisos dos cartões).
    String? custoAntes;
    Color? corCusto;
    String? avisoCusto;
    if (produto != null && bonificacao != null) {
      final medio = bonificacao.medios[produto.id];
      avisoCusto = medio != null
          ? 'grátis · médio ${_moeda.format(produto.custo)} → ${_moeda.format(medio)}'
          : 'grátis · sem estoque pago, fica ${_moeda.format(produto.custo)}';
      corCusto = medio == null ? cores.error : null;
    } else if (produto != null) {
      if (item.custoUnitario <= 0) {
        avisoCusto = 'nota sem custo: mantém ${_moeda.format(produto.custo)}';
      } else if (_custosDivergem(produto.custo, item.custoUnitario)) {
        custoAntes = 'antes ${_moeda.format(produto.custo)}';
        corCusto = item.custoUnitario > produto.custo ? laranja : cores.primary;
      }
    }

    // Margem (informativa): preço de venda atual × custo antes e depois.
    String margem = '—';
    Color? corMargem;
    if (produto != null && produto.precoVendaAtual > 0) {
      final preco = produto.precoVendaAtual;
      final custoNovo = bonificacao != null
          ? (bonificacao.medios[produto.id] ?? produto.custo)
          : (item.custoUnitario > 0 ? item.custoUnitario : produto.custo);
      final antes = (preco - produto.custo) / preco;
      final depois = (preco - custoNovo) / preco;
      margem = _custosDivergem(produto.custo, custoNovo) ? '${_pct(antes)} → ${_pct(depois)}' : _pct(depois);
      if (depois < antes - 0.0001) corMargem = laranja;
      if (depois < 0) corMargem = cores.error;
    }

    final fundo = semVinculo
        ? cores.error.withValues(alpha: 0.06)
        : custoMaior
            ? Colors.orange.withValues(alpha: 0.07)
            : null;

    return Container(
      decoration: BoxDecoration(
        color: fundo,
        border: Border(bottom: BorderSide(color: cores.outlineVariant.withValues(alpha: 0.4))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: _linhaPc(
        compacto: compacto,
        icone: Tooltip(
          message: semVinculo
              ? 'Sem vínculo: não soma no estoque'
              : item.usoInterno
                  ? 'Uso interno/bonificação: não entra no estoque'
                  : 'Vinculado',
          child: Icon(semVinculo ? Icons.error : (item.usoInterno ? Icons.cleaning_services_outlined : Icons.check_circle),
              size: 18, color: semVinculo ? cores.error : (item.usoInterno ? cores.onSurfaceVariant : Colors.green.shade600)),
        ),
        nota: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.descricaoNfe, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
            Text(
              [
                item.eanNfe.isEmpty ? 'sem código de barras' : 'EAN ${item.eanNfe}',
                if ((item.codigoFornecedor ?? '').isNotEmpty) 'cód. ${item.codigoFornecedor}',
                if (embalagem > 1 && _nfe != null) '${_formatarQuantidade(_nfe!.itens[i].quantidade)} cx de $embalagem',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: apagado,
            ),
          ],
        ),
        produto: semVinculo && compacto
            ? Row(
                children: [
                  IconButton.outlined(
                    tooltip: 'Vincular a um produto existente',
                    onPressed: () => _vincularProduto(i),
                    icon: Icon(Icons.link, size: 18, color: cores.error),
                    style: IconButton.styleFrom(side: BorderSide(color: cores.error), visualDensity: VisualDensity.compact),
                  ),
                  const SizedBox(width: 4),
                  IconButton.outlined(
                    tooltip: 'Cadastrar produto novo',
                    onPressed: () => _cadastrarNovoProduto(i),
                    icon: const Icon(Icons.add_box_outlined, size: 18),
                    style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
                  ),
                  const SizedBox(width: 4),
                  IconButton.outlined(
                    tooltip: 'Uso interno / bonificação (não entra no estoque)',
                    onPressed: () => _alternarUsoInterno(i),
                    icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                    style: IconButton.styleFrom(visualDensity: VisualDensity.compact),
                  ),
                ],
              )
            : item.usoInterno && !item.casado
            ? Row(
                children: [
                  Expanded(
                    child: Text('Uso interno / bonificação — não entra no estoque',
                        style: TextStyle(fontSize: 12, color: cores.onSurfaceVariant, fontStyle: FontStyle.italic)),
                  ),
                  TextButton(
                    onPressed: () => _alternarUsoInterno(i),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Desfazer'),
                  ),
                ],
              )
            : semVinculo
            ? Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  OutlinedButton(
                    onPressed: () => _vincularProduto(i),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: cores.error,
                      side: BorderSide(color: cores.error),
                    ),
                    child: const Text('Vincular'),
                  ),
                  OutlinedButton(
                    onPressed: () => _cadastrarNovoProduto(i),
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Cadastrar novo'),
                  ),
                  TextButton(
                    onPressed: () => _alternarUsoInterno(i),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Uso interno'),
                  ),
                ],
              )
            : produto == null
                ? Text('Produto vinculado não encontrado (pode ter sido excluído) — vincule novamente.',
                    style: TextStyle(fontSize: 12, color: cores.error))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(produto.nome,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                      InkWell(
                        onTap: () => _vincularProduto(i),
                        child: Text('trocar vínculo', style: TextStyle(fontSize: 11.5, color: cores.primary)),
                      ),
                    ],
                  ),
        qtd: _campoPc(
          controller: _controllerQuantidade(i),
          foco: _focoPc('qtd', i),
          proximo: () => descer('qtd'),
          formatos: [DecimalInputFormatter()],
          onChanged: (_) => _digitarQuantidadeOuCusto(i),
        ),
        cx: _campoPc(
          controller: _controllerEmbalagem(i),
          foco: _focoPc('cx', i),
          proximo: () => descer('cx'),
          formatos: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (texto) => _definirEmbalagem(i, texto),
        ),
        custo: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _campoPc(
              controller: _controllerCusto(i),
              foco: _focoPc('custo', i),
              proximo: () => descer('custo'),
              habilitado: !_ehBonificacao,
              formatos: [MoedaInputFormatter()],
              estilo: TextStyle(color: corCusto, fontWeight: corCusto != null ? FontWeight.w700 : null),
              onChanged: (_) => _digitarQuantidadeOuCusto(i),
            ),
            if (custoAntes != null || avisoCusto != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(avisoCusto ?? custoAntes!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: corCusto ?? cores.onSurfaceVariant)),
              ),
            if (compacto && margem != '—')
              Text('margem $margem',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11, color: corMargem ?? cores.onSurfaceVariant, fontWeight: corMargem != null ? FontWeight.w700 : null)),
          ],
        ),
        margem: Text(margem,
            style: TextStyle(fontSize: 12.5, color: corMargem, fontWeight: corMargem != null ? FontWeight.w700 : null)),
        validade: _campoPc(
          controller: _controllerValidade(i),
          foco: _focoPc('validade', i),
          proximo: () => descer('validade'),
          alinhamento: TextAlign.left,
          dica: 'DD/MM/AAAA',
          formatos: [DataInputFormatter()],
          onChanged: (texto) => _digitarValidade(i, texto),
        ),
        total: Text(_moeda.format(item.valorTotal),
            textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
      ),
    );
  }

  Widget _barraConfirmarPc(BuildContext context) {
    final cores = Theme.of(context).colorScheme;
    final produtos = _produtosPorId;
    final total = _itensResolvidos.length;
    final semVinculo = _itensResolvidos.where((i) => !i.resolvido).length;
    final custoMaior = _itensResolvidos.where((i) => _custoSubiu(i, produtos[i.produtoId])).length;
    return Material(
      elevation: 6,
      color: cores.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: '${total - semVinculo} ${total - semVinculo == 1 ? 'item pronto' : 'itens prontos'}',
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      const TextSpan(text: ' pra dar entrada'),
                    ]),
                    style: const TextStyle(fontSize: 13),
                  ),
                  if (semVinculo > 0)
                    Text('$semVinculo sem vínculo: não ${semVinculo == 1 ? 'vai' : 'vão'} somar no estoque até vincular',
                        style: TextStyle(fontSize: 12.5, color: cores.error)),
                  if (custoMaior > 0)
                    Text('$custoMaior com custo maior: a margem cai (revisar preço depois de confirmar)',
                        style: TextStyle(fontSize: 12.5, color: Colors.orange.shade800)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: _cancelarPrevia,
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
              child: const Text('Cancelar'),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: FilledButton(
                onPressed: _confirmar,
                style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 20)),
                child: Text('Confirmar entrada · ${_moeda.format(_nfe?.valorTotalNota ?? 0)} · Ctrl Enter',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _itemCompacto(BuildContext context, int index, Produto? produto) {
    final item = _itensResolvidos[index];
    final colorScheme = Theme.of(context).colorScheme;
    final validade = _validadeControllers[index]?.text ?? '';
    final secundario = TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12.5);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _itensExpandidos.add(index)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.green, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      produto?.nome ?? item.descricaoNfe,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                    ),
                    Text(
                      '${_formatarQuantidade(item.quantidade)} un. × ${_moeda.format(item.custoUnitario)}'
                      '${validade.isNotEmpty ? ' · validade $validade' : ''}',
                      style: secundario,
                    ),
                    Text('Na nota: ${item.descricaoNfe}', maxLines: 1, overflow: TextOverflow.ellipsis, style: secundario),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(_moeda.format(item.valorTotal), style: const TextStyle(fontWeight: FontWeight.w600)),
              Icon(Icons.expand_more, color: colorScheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  Widget _itemCard(BuildContext context, int index, Produto? produtoCasado, {VoidCallback? onRecolher}) {
    final item = _itensResolvidos[index];
    final colorScheme = Theme.of(context).colorScheme;

    ({String texto, TipoAviso tipo})? avisoCusto;
    if (produtoCasado != null && _ehBonificacao) {
      final bonificacao = _custosMediosBonificacao(_produtosPorId);
      final medio = bonificacao.medios[produtoCasado.id];
      final valorFiscal = _nfe!.itens[index].valorTotal;
      avisoCusto = medio != null
          ? (
              texto: 'Grátis (valor fiscal ${_moeda.format(valorFiscal)}, não pago). '
                  'Custo médio: ${_moeda.format(produtoCasado.custo)} → ${_moeda.format(medio)} '
                  '(${produtoCasado.estoqueAtual} un. pagas no estoque).',
              tipo: TipoAviso.info,
            )
          : (
              texto: 'Grátis, mas não há estoque pago desse produto — o custo fica ${_moeda.format(produtoCasado.custo)}. '
                  'Se existe nota de compra dele, importe-a antes desta.',
              tipo: TipoAviso.alerta,
            );
    } else if (produtoCasado != null) {
      if (item.custoUnitario <= 0) {
        avisoCusto = (
          texto: 'Custo não informado pela nota — mantém ${_moeda.format(produtoCasado.custo)} do cadastro.',
          tipo: TipoAviso.info,
        );
      } else if (_custosDivergem(produtoCasado.custo, item.custoUnitario)) {
        final subiu = item.custoUnitario > produtoCasado.custo;
        avisoCusto = (
          texto: 'Custo ${subiu ? "subiu" : "caiu"}: era ${_moeda.format(produtoCasado.custo)} → nota traz ${_moeda.format(item.custoUnitario)}.',
          tipo: subiu ? TipoAviso.alerta : TipoAviso.info,
        );
      }
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  item.casado ? Icons.check_circle : (item.usoInterno ? Icons.cleaning_services_outlined : Icons.error_outline),
                  color: item.casado ? Colors.green : (item.usoInterno ? colorScheme.onSurfaceVariant : colorScheme.error),
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(item.descricaoNfe, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                Text(_moeda.format(item.valorTotal), style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 30, top: 2),
              child: Text(
                [
                  item.eanNfe.isEmpty ? 'sem código de barras na nota' : 'EAN ${item.eanNfe}',
                  if ((item.codigoFornecedor ?? '').isNotEmpty) 'cód. fornecedor ${item.codigoFornecedor}',
                ].join(' · '),
                style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12.5),
              ),
            ),
            // Sempre mostra o produto vinculado por nome — sem isso, um EAN
            // cadastrado errado casa "silenciosamente" com o produto errado
            // e não tem como perceber antes de confirmar.
            Padding(
              padding: const EdgeInsets.only(left: 30, top: 4),
              child: item.casado
                  ? (produtoCasado != null
                      ? Row(
                          children: [
                            Icon(Icons.inventory_2_outlined, size: 14, color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text('Vinculado a: ${produtoCasado.nome}',
                                  style: TextStyle(color: colorScheme.onSurfaceVariant, fontStyle: FontStyle.italic, fontSize: 12.5)),
                            ),
                          ],
                        )
                      : Text('Produto vinculado não encontrado (pode ter sido excluído) — vincule novamente.',
                          style: TextStyle(color: colorScheme.error, fontSize: 12.5)))
                  : item.usoInterno
                      ? Text('Uso interno / bonificação — não entra no estoque',
                          style: TextStyle(color: colorScheme.onSurfaceVariant, fontStyle: FontStyle.italic, fontSize: 12.5))
                      : const SizedBox.shrink(),
            ),
            if ((_embalagemPorItem[index] ?? 1) > 1 && _nfe != null) ...[
              const SizedBox(height: 10),
              AvisoBanner(
                texto: 'Nota fatura ${_formatarQuantidade(_nfe!.itens[index].quantidade)} embalagem(ns) com '
                    '${_embalagemPorItem[index]} un. cada → entram ${_formatarQuantidade(item.quantidade)} un. '
                    'a ${_moeda.format(item.custoUnitario)} cada.',
                tipo: TipoAviso.info,
              ),
            ],
            if (avisoCusto != null) ...[
              const SizedBox(height: 10),
              AvisoBanner(texto: avisoCusto.texto, tipo: avisoCusto.tipo),
            ],
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _vincularProduto(index),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  icon: const Icon(Icons.link, size: 16),
                  label: Text(item.casado ? 'Trocar vínculo' : 'Vincular existente'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _cadastrarNovoProduto(index),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  icon: const Icon(Icons.add_box_outlined, size: 16),
                  label: const Text('Cadastrar novo'),
                ),
                if (!item.casado)
                  TextButton.icon(
                    onPressed: () => _alternarUsoInterno(index),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    icon: Icon(item.usoInterno ? Icons.undo : Icons.cleaning_services_outlined, size: 16),
                    label: Text(item.usoInterno ? 'Não é uso interno' : 'Uso interno / bonificação'),
                  ),
                if (onRecolher != null)
                  TextButton.icon(
                    onPressed: onRecolher,
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    icon: const Icon(Icons.expand_less, size: 16),
                    label: const Text('Recolher'),
                  ),
                SizedBox(
                  width: 90,
                  child: TextFormField(
                    controller: _controllerQuantidade(index),
                    decoration: const InputDecoration(labelText: 'Qtd.', isDense: true),
                    style: const TextStyle(fontSize: 13),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [DecimalInputFormatter()],
                    onChanged: (_) => _digitarQuantidadeOuCusto(index),
                  ),
                ),
                SizedBox(
                  width: 110,
                  child: TextFormField(
                    controller: _controllerCusto(index),
                    enabled: !_ehBonificacao,
                    decoration: const InputDecoration(labelText: 'Custo unit.', isDense: true),
                    style: const TextStyle(fontSize: 13),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [MoedaInputFormatter()],
                    onChanged: (_) => _digitarQuantidadeOuCusto(index),
                  ),
                ),
                SizedBox(
                  width: 90,
                  child: TextFormField(
                    controller: _controllerEmbalagem(index),
                    decoration: const InputDecoration(labelText: 'Un. por cx', isDense: true),
                    style: const TextStyle(fontSize: 13),
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (texto) => _definirEmbalagem(index, texto),
                  ),
                ),
                SizedBox(
                  width: 150,
                  child: TextFormField(
                    controller: _controllerValidade(index),
                    decoration: const InputDecoration(
                      labelText: 'Validade',
                      hintText: 'DD/MM/AAAA',
                      isDense: true,
                      prefixIcon: Icon(Icons.event_outlined, size: 18),
                    ),
                    style: const TextStyle(fontSize: 13),
                    keyboardType: TextInputType.datetime,
                    inputFormatters: [DataInputFormatter()],
                    onChanged: (texto) => _digitarValidade(index, texto),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Diálogo de busca simples por nome sobre os produtos já carregados —
/// usado pra vincular um item da nota (pendente ou já casado, pra trocar
/// um vínculo errado) a um produto existente.
class _BuscarProdutoDialog extends StatefulWidget {
  final List<Produto> produtos;

  const _BuscarProdutoDialog({required this.produtos});

  @override
  State<_BuscarProdutoDialog> createState() => _BuscarProdutoDialogState();
}

class _BuscarProdutoDialogState extends State<_BuscarProdutoDialog> {
  String _busca = '';

  @override
  Widget build(BuildContext context) {
    final filtrados = _busca.isEmpty
        ? widget.produtos
        : widget.produtos.where((p) => p.bateBusca(_busca)).toList();

    return AlertDialog(
      title: const Text('Vincular a um produto'),
      content: SizedBox(
        width: double.maxFinite,
        height: 400,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(labelText: 'Buscar por nome', prefixIcon: Icon(Icons.search)),
              onChanged: (v) => setState(() => _busca = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: filtrados.length,
                itemBuilder: (context, i) => ListTile(
                  title: Text(filtrados[i].nome),
                  subtitle: Text(filtrados[i].codigoBarras.isEmpty ? 'Sem código de barras cadastrado' : 'EAN: ${filtrados[i].codigoBarras}'),
                  onTap: () => Navigator.pop(context, filtrados[i]),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      ],
    );
  }
}

/// Mostra por que o item da nota não casou sozinho com o produto escolhido
/// (EAN da nota vs. EAN cadastrado) e pergunta se deve corrigir o cadastro.
class _DivergenciaDialog extends StatefulWidget {
  final ItemEntrada item;
  final Produto produto;
  final Produto? outroProdutoComEan;

  const _DivergenciaDialog({required this.item, required this.produto, this.outroProdutoComEan});

  @override
  State<_DivergenciaDialog> createState() => _DivergenciaDialogState();
}

class _DivergenciaDialogState extends State<_DivergenciaDialog> {
  // Com código do fornecedor na nota, o vínculo já fica lembrado por ele —
  // não precisa mexer no EAN do cadastro. Nem quando outro produto já usa
  // esse EAN (duplicaria). O usuário ainda pode marcar se quiser.
  late bool _atualizarCodigo = widget.item.eanNfe.isNotEmpty &&
      widget.outroProdutoComEan == null &&
      (widget.item.codigoFornecedor ?? '').isEmpty;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Confirmar vínculo'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Nota: ${widget.item.descricaoNfe}'),
          Text('EAN na nota: ${widget.item.eanNfe.isEmpty ? "sem código" : widget.item.eanNfe}'),
          const SizedBox(height: 12),
          Text('Cadastro: ${widget.produto.nome}'),
          Text('EAN cadastrado: ${widget.produto.codigoBarras.isEmpty ? "sem código" : widget.produto.codigoBarras}'),
          if ((widget.item.codigoFornecedor ?? '').isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'A próxima nota desse fornecedor já casa sozinha pelo código ${widget.item.codigoFornecedor}.',
              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
          if (widget.outroProdutoComEan != null) ...[
            const SizedBox(height: 8),
            Text(
              'Esse EAN já está em "${widget.outroProdutoComEan!.nome}" — atualizar deixaria os dois produtos com o mesmo código de barras.',
              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (widget.item.eanNfe.isNotEmpty) ...[
            const SizedBox(height: 12),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Atualizar código de barras do produto cadastrado'),
              subtitle: const Text('Troca o código de barras do cadastro pelo da nota'),
              value: _atualizarCodigo,
              onChanged: (v) => setState(() => _atualizarCodigo = v ?? false),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(context, _atualizarCodigo), child: const Text('Vincular')),
      ],
    );
  }
}
