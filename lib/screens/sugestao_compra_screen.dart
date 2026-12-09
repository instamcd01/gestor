import '../utils/busca_marketplace.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/fornecedor.dart';
import '../models/pedido_compra.dart';
import '../models/produto.dart';
import '../models/produto_fornecedor.dart';
import '../providers/auth_provider.dart';
import '../providers/fornecedor_provider.dart';
import '../providers/pedido_compra_provider.dart';
import '../providers/produto_provider.dart';
import '../repositories/entrada_repository.dart';
import '../repositories/pedido_compra_repository.dart';
import '../repositories/produto_fornecedor_repository.dart';
import '../repositories/produto_repository.dart';
import '../utils/busca_utils.dart';
import '../widgets/busca_produto_sheet.dart';
import '../widgets/estado_erro_lista.dart';
import 'pedido_compra_detalhe_screen.dart';

/// Quantidade vendida: inteira sem casa decimal; granel (fração do saco) com 1 casa.
String _formatarQtd(double qtd) =>
    qtd == qtd.roundToDouble() ? qtd.toStringAsFixed(0) : qtd.toStringAsFixed(1).replaceAll('.', ',');

String _formatarDataCurta(DateTime data) =>
    '${data.day.toString().padLeft(2, '0')}/${data.month.toString().padLeft(2, '0')}';

/// Outro fornecedor vinculado ao mesmo produto (comparação de custo total,
/// não só preço — ver [[gestor_pedido_compra_fornecedor]]) — mostrado como
/// dica embaixo do item já incluído no pedido.
class _AlternativaFornecedor {
  final String vinculoId;
  final String fornecedorId;
  final String fornecedorNome;
  final double custoUnitario;
  final int? prazoEntregaDias;

  _AlternativaFornecedor({
    required this.vinculoId,
    required this.fornecedorId,
    required this.fornecedorNome,
    required this.custoUnitario,
    this.prazoEntregaDias,
  });
}

/// Produto que esse fornecedor também vende, mas que hoje está sendo
/// comprado de outro (não entra como item editável aqui — só comparação —
/// pra não arriscar incluir o mesmo produto em 2 pedidos ao mesmo tempo).
class _TambemDisponivel {
  final String produtoId;
  final String produtoNome;
  final String vinculoId;
  final double custoUnitario;
  final int? prazoEntregaDias;
  final double custoEscolhidoAtual;
  final int? prazoEscolhidoAtual;
  final String fornecedorEscolhidoNome;
  final double? precoVenda;

  _TambemDisponivel({
    required this.produtoId,
    required this.produtoNome,
    required this.vinculoId,
    required this.custoUnitario,
    this.prazoEntregaDias,
    required this.custoEscolhidoAtual,
    this.prazoEscolhidoAtual,
    required this.fornecedorEscolhidoNome,
    this.precoVenda,
  });

  bool get maisBarato => custoUnitario < custoEscolhidoAtual;

  /// Margem % se comprado do fornecedor atual (escolhido) vs se comprado
  /// daqui — null se não tem preço de venda cadastrado.
  double? get margemAtual => _margemPara(custoEscolhidoAtual);
  double? get margemAqui => _margemPara(custoUnitario);

  double? _margemPara(double custo) {
    final preco = precoVenda;
    if (preco == null || preco <= 0) return null;
    return (preco - custo) / preco;
  }
}

/// Item sugerido (ou adicionado manualmente) dentro de um grupo de
/// fornecedor, com a quantidade editável antes de virar pedido de verdade.
class _ItemEditavel {
  final String produtoId;
  final String produtoNome;
  final int? quantidadeSugerida;
  final int estoqueAtual;
  int quantidadePedida;
  bool incluido;
  ProdutoFornecedor? vinculo; // custo base + faixas de desconto, se cadastrado
  double custoAvulso; // usado quando não há vínculo produto-fornecedor cadastrado

  /// Custo/data da última vez que esse produto foi comprado de verdade
  /// (`itens_entrada`, qualquer fornecedor) — pra avisar se o custo desse
  /// pedido está subindo ou descendo em relação à última compra real.
  ({double custoUnitario, String fornecedorNome, DateTime dataEntrada})? ultimaCompra;

  /// Outros fornecedores vinculados a esse produto (só produto A/B — ver
  /// Kraljic na RPC) — ordenado do mais barato pro mais caro.
  List<_AlternativaFornecedor> alternativas;

  /// Prazo de entrega do fornecedor ATUAL (o dono deste item) — pra
  /// comparar custo total (preço + prazo), não só preço, com as
  /// alternativas.
  final int? prazoFornecedorAtual;

  /// Preço de venda atual do produto (catálogo) — pra mostrar o impacto
  /// real na margem de trocar de fornecedor, não só "ficou mais barato".
  final double? precoVenda;

  /// Venda média diária já corrigida (só dias com estoque) e quantos dias
  /// o produto ficou em falta na janela — vêm da RPC.
  final double vendaMediaDiaria;
  final int diasSemEstoque;

  /// Já pedido e ainda não recebido — a sugestão já desconta isso.
  final int quantidadeACaminho;

  /// Ver [SugestaoCompra.emObservacao] / estoque mínimo efetivo.
  final bool emObservacao;
  final int vendas12Meses;
  final DateTime? ultimaVenda;
  final int vendas3Meses;
  final int diasComEstoque3Meses;
  final int estoqueMinimoCadastrado;
  final int estoqueMinimoEfetivo;

  /// Vendido na janela de análise e em quantos pedidos (09/12) — null em
  /// item adicionado à mão (não veio da sugestão).
  final double vendasPeriodo;
  final int pedidosPeriodo;
  final int? diasAnalise;
  final int? diasCobertura;

  /// Fabricante do produto (cadastro) — usado pra organizar a lista do
  /// fornecedor igual ao catálogo da distribuidora (pedido do usuário 09/10).
  final String? fabricante;

  /// Marca/linha (ex: Golden, Premier — as duas da PremieRpet). Quando é
  /// diferente do fabricante, o grupo vira "PremieRpet · Golden".
  final String? marca;

  /// Código do produto NO fornecedor (vem das notas importadas) — pra bater
  /// com o catálogo dele na hora de pedir.
  String? get codigoFornecedor {
    final codigo = vinculo?.codigoProdutoFornecedor?.trim();
    return codigo == null || codigo.isEmpty ? null : codigo;
  }

  _ItemEditavel({
    required this.produtoId,
    required this.produtoNome,
    this.quantidadeSugerida,
    this.estoqueAtual = 0,
    required this.quantidadePedida,
    this.incluido = true,
    this.vinculo,
    this.custoAvulso = 0,
    this.ultimaCompra,
    this.alternativas = const [],
    this.prazoFornecedorAtual,
    this.precoVenda,
    this.vendaMediaDiaria = 0,
    this.diasSemEstoque = 0,
    this.quantidadeACaminho = 0,
    this.emObservacao = false,
    this.vendas12Meses = 0,
    this.ultimaVenda,
    this.vendas3Meses = 0,
    this.diasComEstoque3Meses = 0,
    this.estoqueMinimoCadastrado = 0,
    this.estoqueMinimoEfetivo = 0,
    this.vendasPeriodo = 0,
    this.pedidosPeriodo = 0,
    this.diasAnalise,
    this.diasCobertura,
    this.fabricante,
    this.marca,
  });

  /// Zerado e com venda: cada dia assim é venda perdida.
  /// Em observação (quase não vende) não conta como falta: não é venda perdida.
  bool get emFalta => !emObservacao && estoqueAtual <= 0 && vendaMediaDiaria > 0;

  /// Ainda tem, mas não dura até o pedido chegar (prazo do fornecedor) —
  /// ainda dá pra salvar pedindo agora.
  bool get acabaAntesDeChegar {
    final prazo = prazoFornecedorAtual;
    if (emObservacao || estoqueAtual <= 0 || vendaMediaDiaria <= 0 || prazo == null) return false;
    return estoqueAtual / vendaMediaDiaria < prazo;
  }

  /// No ritmo do período analisado (vendido ÷ dias × cobertura), quanto
  /// faltaria pra cobrir a cobertura com o que vai ter (estoque + a caminho
  /// + o que está sendo pedido). Só com venda em 2+ pedidos: 1 pedido grande
  /// (cliente levou a caixa) não é ritmo. null = não falta.
  int? get faltaPeloRitmoDoPeriodo {
    final dias = diasAnalise, cobertura = diasCobertura;
    if (dias == null || cobertura == null || dias <= 0 || pedidosPeriodo < 2) return null;
    final precisa = (vendasPeriodo / dias * cobertura).ceil();
    final vaiTer = estoqueAtual + quantidadeACaminho + (incluido ? quantidadePedida : 0);
    return precisa > vaiTer ? precisa - vaiTer : null;
  }

  double? get diasDeEstoque => vendaMediaDiaria > 0 ? estoqueAtual / vendaMediaDiaria : null;

  /// Quanto se deixa de vender por dia (a preço de venda; sem preço
  /// cadastrado, usa o custo pra não sumir do cálculo).
  double get vendaPorDia => vendaMediaDiaria * ((precoVenda ?? 0) > 0 ? precoVenda! : custoUnitario);
  double get vendaParadaPorDia => emFalta ? vendaPorDia : 0;
  double get vendaEmRiscoPorDia => acabaAntesDeChegar ? vendaPorDia : 0;

  /// Margem % atual sobre o preço de venda — null se não tem preço
  /// cadastrado ou é zero (evita divisão por zero/dado sem sentido).
  double? get margemAtual {
    final preco = precoVenda;
    if (preco == null || preco <= 0) return null;
    return (preco - custoUnitario) / preco;
  }

  double get custoUnitario => vinculo?.custoParaQuantidade(quantidadePedida) ?? custoAvulso;
  double get subtotal => incluido ? quantidadePedida * custoUnitario : 0;

  ({int unidadesFaltando, double economiaPorUnidade})? get proximaFaixa =>
      vinculo?.proximaFaixa(quantidadePedida);

  /// Diferença percentual do custo deste pedido vs a última compra real —
  /// null se não há histórico ou a diferença é desprezível (<1%).
  double? get variacaoVsUltimaCompra {
    final ultima = ultimaCompra;
    if (ultima == null || ultima.custoUnitario <= 0) return null;
    final variacao = (custoUnitario - ultima.custoUnitario) / ultima.custoUnitario;
    return variacao.abs() < 0.01 ? null : variacao;
  }

  /// Só as alternativas realmente mais baratas — é isso que vale como
  /// munição de negociação, mostrar uma mais cara aqui não ajuda em nada.
  _AlternativaFornecedor? get alternativaMaisBarata {
    final maisBaratas = alternativas.where((a) => a.custoUnitario < custoUnitario).toList();
    return maisBaratas.isEmpty ? null : maisBaratas.first;
  }
}

class _GrupoFornecedor {
  final Fornecedor fornecedor;
  final List<_ItemEditavel> itens;
  final List<_TambemDisponivel> tambemDisponiveis;

  /// Prazo usado no cálculo (medido > cadastrado > estimado pela nota) e
  /// de onde veio — ver `prazo_entrega_efetivo_fornecedores`.
  final int? prazoEntregaDias;
  final String? prazoOrigem;

  _GrupoFornecedor({
    required this.fornecedor,
    required this.itens,
    this.tambemDisponiveis = const [],
    this.prazoEntregaDias,
    this.prazoOrigem,
  });

  String get fornecedorId => fornecedor.id!;
  String get fornecedorNome => fornecedor.nome;

  int get qtdEmFalta => itens.where((i) => i.emFalta).length;
  int get qtdEmObservacao => itens.where((i) => i.emObservacao).length;
  int get qtdAcabaAntesDeChegar => itens.where((i) => i.acabaAntesDeChegar).length;
  double get vendaParadaPorDia => itens.fold(0, (t, i) => t + i.vendaParadaPorDia);
  double get vendaEmRiscoPorDia => itens.fold(0, (t, i) => t + i.vendaEmRiscoPorDia);

  /// 2 = tem item em falta que vende, 1 = só risco de faltar, 0 = reposição.
  int get nivelUrgencia => qtdEmFalta > 0 ? 2 : (qtdAcabaAntesDeChegar > 0 ? 1 : 0);

  /// Urgência em dinheiro, não em contagem: 23 itens em falta que vendem
  /// pouco pesam menos que 5 que vendem muito.
  static int compararUrgencia(_GrupoFornecedor a, _GrupoFornecedor b) {
    for (final c in [
      b.nivelUrgencia.compareTo(a.nivelUrgencia),
      b.vendaParadaPorDia.compareTo(a.vendaParadaPorDia),
      b.vendaEmRiscoPorDia.compareTo(a.vendaEmRiscoPorDia),
      b.total.compareTo(a.total),
    ]) {
      if (c != 0) return c;
    }
    return a.fornecedorNome.compareTo(b.fornecedorNome);
  }

  /// Dentro do fornecedor: em falta primeiro (maior venda perdida no topo),
  /// depois os que acabam antes de chegar, depois o resto como vinha.
  void ordenarItensPorUrgencia() {
    final ordemOriginal = {for (var i = 0; i < itens.length; i++) itens[i]: i};
    int nivel(_ItemEditavel i) => i.emFalta ? 2 : (i.acabaAntesDeChegar ? 1 : (i.emObservacao ? -1 : 0));
    itens.sort((a, b) {
      final n = nivel(b).compareTo(nivel(a));
      if (n != 0) return n;
      final v = (b.vendaParadaPorDia + b.vendaEmRiscoPorDia).compareTo(a.vendaParadaPorDia + a.vendaEmRiscoPorDia);
      if (v != 0) return v;
      return ordemOriginal[a]!.compareTo(ordemOriginal[b]!);
    });
  }
  double? get valorMinimoPedido => fornecedor.valorMinimoPedido;

  double get total => itens.fold(0, (soma, i) => soma + i.subtotal);
  bool get atingiuMinimo => valorMinimoPedido == null || total >= valorMinimoPedido!;
}

class SugestaoCompraScreen extends StatefulWidget {
  const SugestaoCompraScreen({super.key});

  @override
  State<SugestaoCompraScreen> createState() => _SugestaoCompraScreenState();
}

class _SugestaoCompraScreenState extends State<SugestaoCompraScreen> {
  int _diasAnalise = 30;
  int _diasCobertura = 30;
  List<_GrupoFornecedor> _grupos = [];
  bool _montandoGrupos = false;
  final Set<String> _criandoPedidoPara = {};
  final _buscaFornecedorController = TextEditingController();
  String _buscaFornecedor = '';

  /// Como organizar os itens dentro de cada fornecedor — lembrado neste
  /// aparelho. Fabricante = igual ao catálogo da distribuidora (montar o
  /// pedido com o catálogo aberto); urgência = em falta primeiro.
  bool _porFabricante = false;
  static const _chavePorFabricante = 'sugestao_compra_organizar_por_fabricante';

  @override
  void initState() {
    super.initState();
    _carregar();
    _carregarOrganizacao();
  }

  Future<void> _carregarOrganizacao() async {
    final prefs = await SharedPreferences.getInstance();
    final salvo = prefs.getBool(_chavePorFabricante);
    if (salvo == null || !mounted) return;
    setState(() => _porFabricante = salvo);
  }

  Future<void> _alterarOrganizacao(bool porFabricante) async {
    setState(() => _porFabricante = porFabricante);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_chavePorFabricante, porFabricante);
  }

  @override
  void dispose() {
    _buscaFornecedorController.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    final fornecedorProvider = context.read<FornecedorProvider>();
    if (fornecedorProvider.fornecedores.isEmpty) {
      await fornecedorProvider.carregar();
    }
    final provider = context.read<PedidoCompraProvider>();
    await provider.carregarSugestoes(diasAnalise: _diasAnalise, diasCobertura: _diasCobertura);
    if (!mounted) return;

    // Melhor esforço: sem pedido recebido ainda pra calcular, segue só com
    // o prazo cadastrado no fornecedor (comportamento de sempre).
    Map<String, DesempenhoFornecedor> desempenho = {};
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId != null) {
      try {
        desempenho = await PedidoCompraRepository().buscarDesempenhoFornecedores(empresaId: empresaId);
      } catch (_) {}
    }
    if (!mounted) return;

    await _montarGrupos(provider.sugestoes, fornecedorProvider.fornecedores, desempenho);
  }

  /// Busca os vínculos produto-fornecedor (com faixas de desconto) dos
  /// produtos sugeridos, pra poder calcular o custo por faixa, a dica de
  /// "peça mais N e economize", comparar com outros fornecedores do mesmo
  /// produto e com o último custo pago de verdade (`itens_entrada`) — a RPC
  /// só devolve o custo já aplicado na quantidade sugerida, não esse
  /// contexto todo.
  Future<void> _montarGrupos(
    List<SugestaoCompra> sugestoes,
    List<Fornecedor> fornecedores,
    Map<String, DesempenhoFornecedor> desempenho,
  ) async {
    setState(() => _montandoGrupos = true);
    // Preço de venda atual (catálogo já carregado em memória) — usado só
    // pra mostrar o impacto na margem de trocar de fornecedor, nunca
    // alterado por esta tela.
    final produtosCatalogo = context.read<ProdutoProvider>().produtos;
    final precoPorProduto = {
      for (final p in produtosCatalogo)
        if (p.id != null) p.id!: p.preco,
    };
    final fabricantePorProduto = {
      for (final p in produtosCatalogo)
        if (p.id != null) p.id!: p.fabricante,
    };
    final marcaPorProduto = {
      for (final p in produtosCatalogo)
        if (p.id != null) p.id!: p.empresa,
    };
    var todosVinculosPorProduto = <String, List<ProdutoFornecedor>>{};
    try {
      todosVinculosPorProduto =
          await ProdutoFornecedorRepository().listarPorProdutos(sugestoes.map((s) => s.produtoId).toSet().toList());
    } catch (_) {
      // Sem vínculo detalhado, segue só com o custo que já veio da RPC.
    }

    Map<String, ({double custoUnitario, String fornecedorNome, DateTime dataEntrada})> ultimosCustos = {};
    try {
      ultimosCustos = await EntradaRepository().buscarUltimoCustoPorProduto(sugestoes.map((s) => s.produtoId).toList());
    } catch (_) {
      // Sem histórico de compra, segue sem o aviso de variação de custo.
    }

    Fornecedor resolverFornecedor(String fornecedorId, String nomeFallback, int? prazoFallback) {
      final encontrados = fornecedores.where((f) => f.id == fornecedorId).toList();
      return encontrados.isNotEmpty
          ? encontrados.first
          : Fornecedor(id: fornecedorId, nome: nomeFallback, prazoEntregaDias: prazoFallback);
    }

    // A RPC já devolve o melhor prazo que tem (medido do pedido até a
    // entrada da nota > cadastrado > estimado pela nota). O desempenho
    // (só pedidos marcados como recebidos) fica de reserva pra quando ela
    // não souber nada.
    int? prazoEfetivo(String fornecedorId, int? prazoRpc) =>
        prazoRpc ?? desempenho[fornecedorId]?.prazoMedioRealDias?.round();

    // A RPC agora pode trazer mais de uma linha por produto (uma por
    // fornecedor vinculado, só pra produto A/B — ver classe_abc). Agrupa
    // por produto primeiro pra separar "o fornecedor que seria usado de
    // verdade" (fornecedorEscolhido=true, vira item editável de pedido) das
    // alternativas (só comparação, nunca 2 pedidos do mesmo produto de
    // uma vez sem querer).
    final porProduto = <String, List<SugestaoCompra>>{};
    for (final s in sugestoes) {
      porProduto.putIfAbsent(s.produtoId, () => []).add(s);
    }

    final grupos = <String, _GrupoFornecedor>{};
    for (final linhas in porProduto.values) {
      final escolhida = linhas.where((s) => s.fornecedorEscolhido).firstOrNull ?? linhas.first;
      final alternativasRows = linhas.where((s) => s.fornecedorId != escolhida.fornecedorId).toList();
      final vinculosDoProduto = todosVinculosPorProduto[escolhida.produtoId] ?? [];
      final vinculoEscolhido = vinculosDoProduto.where((v) => v.fornecedorId == escolhida.fornecedorId).firstOrNull;

      final alternativas = alternativasRows.map((alt) {
        final vinculoAlt = vinculosDoProduto.where((v) => v.fornecedorId == alt.fornecedorId).firstOrNull;
        return _AlternativaFornecedor(
          vinculoId: vinculoAlt?.id ?? '',
          fornecedorId: alt.fornecedorId,
          fornecedorNome: alt.fornecedorNome,
          custoUnitario: vinculoAlt?.custoUnitario ?? alt.custoUnitario,
          prazoEntregaDias: prazoEfetivo(alt.fornecedorId, alt.prazoEntregaDias),
        );
      }).toList()
        ..sort((a, b) => a.custoUnitario.compareTo(b.custoUnitario));

      final grupoEscolhido = grupos.putIfAbsent(
        escolhida.fornecedorId,
        () => _GrupoFornecedor(
          fornecedor: resolverFornecedor(escolhida.fornecedorId, escolhida.fornecedorNome, escolhida.prazoEntregaDias),
          itens: [],
          tambemDisponiveis: [],
          prazoEntregaDias: prazoEfetivo(escolhida.fornecedorId, escolhida.prazoEntregaDias),
          prazoOrigem: escolhida.prazoOrigem,
        ),
      );

      grupoEscolhido.itens.add(_ItemEditavel(
        produtoId: escolhida.produtoId,
        produtoNome: escolhida.produtoNome,
        quantidadeSugerida: escolhida.quantidadeSugerida,
        estoqueAtual: escolhida.estoqueAtual,
        quantidadePedida: escolhida.quantidadeSugerida,
        // Sugestão 0 (ex: pedido a caminho já cobre) aparece, mas desmarcado.
        incluido: escolhida.quantidadeSugerida > 0,
        vinculo: vinculoEscolhido,
        custoAvulso: escolhida.custoUnitario,
        ultimaCompra: ultimosCustos[escolhida.produtoId],
        alternativas: alternativas,
        prazoFornecedorAtual: prazoEfetivo(escolhida.fornecedorId, escolhida.prazoEntregaDias),
        precoVenda: precoPorProduto[escolhida.produtoId],
        vendaMediaDiaria: escolhida.vendaMediaDiaria,
        diasSemEstoque: escolhida.diasSemEstoque,
        quantidadeACaminho: escolhida.quantidadeACaminho,
        emObservacao: escolhida.emObservacao,
        vendas12Meses: escolhida.vendas12Meses,
        ultimaVenda: escolhida.ultimaVenda,
        vendas3Meses: escolhida.vendas3Meses,
        diasComEstoque3Meses: escolhida.diasComEstoque3Meses,
        estoqueMinimoCadastrado: escolhida.estoqueMinimoCadastrado,
        estoqueMinimoEfetivo: escolhida.estoqueMinimoEfetivo,
        vendasPeriodo: escolhida.vendasPeriodo,
        pedidosPeriodo: escolhida.pedidosPeriodo,
        diasAnalise: _diasAnalise,
        diasCobertura: _diasCobertura,
        fabricante: fabricantePorProduto[escolhida.produtoId],
        marca: marcaPorProduto[escolhida.produtoId],
      ));

      // Também aparece na lista do(s) outro(s) fornecedor(es) que vendem
      // o mesmo produto — só como comparação (sem checkbox/quantidade),
      // com atalho pra virar o principal se valer a pena.
      for (final alt in alternativasRows) {
        final vinculoAlt = vinculosDoProduto.where((v) => v.fornecedorId == alt.fornecedorId).firstOrNull;
        final grupoAlt = grupos.putIfAbsent(
          alt.fornecedorId,
          () => _GrupoFornecedor(
            fornecedor: resolverFornecedor(alt.fornecedorId, alt.fornecedorNome, alt.prazoEntregaDias),
            itens: [],
            tambemDisponiveis: [],
            prazoEntregaDias: prazoEfetivo(alt.fornecedorId, alt.prazoEntregaDias),
            prazoOrigem: alt.prazoOrigem,
          ),
        );
        grupoAlt.tambemDisponiveis.add(_TambemDisponivel(
          produtoId: escolhida.produtoId,
          produtoNome: escolhida.produtoNome,
          vinculoId: vinculoAlt?.id ?? '',
          custoUnitario: vinculoAlt?.custoUnitario ?? alt.custoUnitario,
          prazoEntregaDias: prazoEfetivo(alt.fornecedorId, alt.prazoEntregaDias),
          custoEscolhidoAtual: vinculoEscolhido?.custoUnitario ?? escolhida.custoUnitario,
          prazoEscolhidoAtual: prazoEfetivo(escolhida.fornecedorId, escolhida.prazoEntregaDias),
          fornecedorEscolhidoNome: escolhida.fornecedorNome,
          precoVenda: precoPorProduto[escolhida.produtoId],
        ));
      }
    }

    if (!mounted) return;
    setState(() {
      for (final g in grupos.values) {
        g.ordenarItensPorUrgencia();
      }
      _grupos = grupos.values.toList()..sort(_GrupoFornecedor.compararUrgencia);
      _montandoGrupos = false;
    });
  }

  final Set<String> _trocandoPrincipalPara = {};

  /// Troca o fornecedor principal desse produto e recarrega a sugestão
  /// inteira — mais simples e seguro que tentar atualizar só um pedaço do
  /// estado local (o recálculo de quantidade/custo por faixa dependeria
  /// de tudo de novo mesmo).
  Future<void> _tornarPrincipal(String vinculoId, String produtoId) async {
    if (vinculoId.isEmpty) return;
    setState(() => _trocandoPrincipalPara.add(vinculoId));
    try {
      await ProdutoFornecedorRepository().marcarComoPrincipal(vinculoId, produtoId);
      await _carregar();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Não foi possível trocar o fornecedor principal: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _trocandoPrincipalPara.remove(vinculoId));
    }
  }

  /// Tira o produto da sugestão: pausa 30 dias ou "não sugerir mais" (só
  /// afeta a sugestão de compra). Some da lista na hora, com Desfazer.
  Future<void> _tirarDaSugestao(_GrupoFornecedor grupo, _ItemEditavel item, bool naoSugerir) async {
    final hoje = DateTime.now();
    final pausarAte = naoSugerir ? null : DateTime(hoje.year, hoje.month, hoje.day + 30);
    final indice = grupo.itens.indexOf(item);
    try {
      await ProdutoRepository().definirSugestaoCompra(item.produtoId, naoSugerir: naoSugerir, pausarAte: pausarAte);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não foi possível tirar da sugestão: $e')));
      }
      return;
    }
    if (!mounted) return;
    setState(() => grupo.itens.remove(item));
    final ate = pausarAte == null ? '' : '${pausarAte.day.toString().padLeft(2, '0')}/${pausarAte.month.toString().padLeft(2, '0')}';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(naoSugerir
            ? '${item.produtoNome} não será mais sugerido.'
            : '${item.produtoNome} fora da sugestão até $ate.'),
        action: SnackBarAction(
          label: 'Desfazer',
          onPressed: () async {
            await ProdutoRepository().definirSugestaoCompra(item.produtoId);
            if (!mounted) return;
            setState(() => grupo.itens.insert(indice.clamp(0, grupo.itens.length), item));
          },
        ),
      ),
    );
  }

  Future<void> _adicionarProdutoManual(_GrupoFornecedor grupo) async {
    final produtos = context.read<ProdutoProvider>().produtos;
    final jaNoGrupo = grupo.itens.map((i) => i.produtoId).toSet();
    // Kit não se compra de fornecedor (é montado a partir de produtos já
    // em estoque) — fora daqui desde que kit passou a entrar em
    // ProdutoProvider.produtos (09/09).
    final disponiveis = produtos
        .where((p) => p.ativo && p.id != null && !p.ehKit && !jaNoGrupo.contains(p.id))
        .toList()
      ..sort((a, b) => a.nome.compareTo(b.nome));

    final produtoEscolhido = await showModalBottomSheet<Produto>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => BuscaProdutoSheet(produtos: disponiveis),
    );
    if (produtoEscolhido == null || !mounted) return;

    ProdutoFornecedor? vinculo;
    try {
      final vinculos = await ProdutoFornecedorRepository().listarPorProduto(produtoEscolhido.id!);
      final match = vinculos.where((v) => v.fornecedorId == grupo.fornecedorId).toList();
      vinculo = match.isNotEmpty ? match.first : null;
    } catch (_) {}

    setState(() {
      grupo.itens.add(_ItemEditavel(
        produtoId: produtoEscolhido.id!,
        produtoNome: produtoEscolhido.nome,
        estoqueAtual: produtoEscolhido.estoqueAtual,
        quantidadePedida: vinculo?.multiploCompra ?? 1,
        vinculo: vinculo,
        custoAvulso: vinculo?.custoUnitario ?? produtoEscolhido.custo,
        fabricante: produtoEscolhido.fabricante,
        marca: produtoEscolhido.empresa,
      ));
    });
  }

  Future<void> _criarPedido(_GrupoFornecedor grupo) async {
    final itensIncluidos = grupo.itens.where((i) => i.incluido && i.quantidadePedida > 0).toList();
    if (itensIncluidos.isEmpty) return;

    setState(() => _criandoPedidoPara.add(grupo.fornecedorId));
    try {
      final provider = context.read<PedidoCompraProvider>();
      final authProvider = context.read<AuthProvider>();

      final novo = await provider.criarPedido(
        pedido: PedidoCompra(fornecedor: grupo.fornecedor),
        itens: itensIncluidos
            .map((i) => ItemPedidoCompra(
                  produtoId: i.produtoId,
                  produtoNome: i.produtoNome,
                  quantidadeSugerida: i.quantidadeSugerida,
                  quantidadePedida: i.quantidadePedida,
                  custoUnitario: i.custoUnitario,
                  origem: i.quantidadeSugerida != null ? OrigemItemPedidoCompra.sugestao : OrigemItemPedidoCompra.manual,
                ))
            .toList(),
        criadoPor: authProvider.usuarioAtual?.id,
      );

      if (!mounted) return;
      setState(() => _grupos = _grupos.where((g) => g.fornecedorId != grupo.fornecedorId).toList());

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Pedido criado para ${grupo.fornecedorNome}'),
          action: SnackBarAction(
            label: 'Ver pedido',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => PedidoCompraDetalheScreen(pedidoId: novo.id!)),
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Erro ao criar pedido: $e')));
    } finally {
      if (mounted) setState(() => _criandoPedidoPara.remove(grupo.fornecedorId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<PedidoCompraProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sugestão de Compra'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), tooltip: 'Recalcular', onPressed: _carregar),
        ],
      ),
      body: Column(
        children: [
          const _CardCrescimento(),
          const _CardSazonalidade(),
          _FiltrosAnalise(
            diasAnalise: _diasAnalise,
            diasCobertura: _diasCobertura,
            onAplicar: (dias, cobertura) {
              setState(() {
                _diasAnalise = dias;
                _diasCobertura = cobertura;
              });
              _carregar();
            },
          ),
          if (provider.carregandoSugestoes || _montandoGrupos)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (provider.erro != null)
            Expanded(child: EstadoErroLista(mensagem: provider.erro!, onTentarNovamente: _carregar))
          else if (_grupos.isEmpty)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check_circle_outline, size: 56, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(height: 16),
                      Text(
                        'Nenhuma reposição necessária no momento',
                        style: Theme.of(context).textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Com base nas vendas dos últimos $_diasAnalise dias, pra um pedido durar $_diasCobertura dias.',
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            )
          else ...[
            // Conforme mais fornecedores forem cadastrados essa lista cresce
            // — busca por nome pra achar rápido sem rolar a tela toda.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(
                children: [
                  const Text('Organizar itens por:', style: TextStyle(fontSize: 13)),
                  const SizedBox(width: 8),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Urgência'), icon: Icon(Icons.priority_high, size: 16)),
                      ButtonSegment(value: true, label: Text('Fabricante'), icon: Icon(Icons.factory_outlined, size: 16)),
                    ],
                    selected: {_porFabricante},
                    showSelectedIcon: false,
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    onSelectionChanged: (v) => _alterarOrganizacao(v.first),
                  ),
                ],
              ),
            ),
            if (_grupos.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: TextField(
                  controller: _buscaFornecedorController,
                  decoration: InputDecoration(
                    hintText: 'Buscar fornecedor...',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    suffixIcon: _buscaFornecedor.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _buscaFornecedorController.clear();
                              setState(() => _buscaFornecedor = '');
                            },
                          ),
                  ),
                  onChanged: (v) => setState(() => _buscaFornecedor = v),
                ),
              ),
            Expanded(
              child: Builder(builder: (context) {
                final gruposFiltrados = _buscaFornecedor.trim().isEmpty
                    ? _grupos
                    : _grupos
                        .where((g) => g.fornecedorNome.toLowerCase().contains(_buscaFornecedor.trim().toLowerCase()))
                        .toList();
                // Só uns poucos fornecedores cadastrados hoje: mantém tudo
                // aberto, igual sempre foi. Conforme a lista crescer, os
                // cards nascem recolhidos (só o resumo) e você expande só o
                // que for mexer — evita virar uma rolagem gigante.
                final expandirPorPadrao = _grupos.length <= 3;
                return ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: gruposFiltrados.length,
                  itemBuilder: (context, index) => _GrupoFornecedorCard(
                    key: ValueKey(gruposFiltrados[index].fornecedorId),
                    grupo: gruposFiltrados[index],
                    criando: _criandoPedidoPara.contains(gruposFiltrados[index].fornecedorId),
                    expandidoPorPadrao: expandirPorPadrao,
                    porFabricante: _porFabricante,
                    trocandoPrincipalPara: _trocandoPrincipalPara,
                    onMudou: () => setState(() {}),
                    onAdicionarProduto: () => _adicionarProdutoManual(gruposFiltrados[index]),
                    onCriarPedido: () => _criarPedido(gruposFiltrados[index]),
                    onTornarPrincipal: _tornarPrincipal,
                    onTirarDaSugestao: (item, naoSugerir) => _tirarDaSugestao(gruposFiltrados[index], item, naoSugerir),
                  ),
                );
              }),
            ),
          ],
        ],
      ),
    );
  }
}

/// Tendência de vendas da LOJA (regressão linear sobre as últimas 12
/// semanas, `indice_crescimento_loja`) — ao contrário da sazonalidade
/// abaixo, ESSA já ajusta a quantidade sugerida sozinha (multiplicador
/// travado entre 0,7x e 1,5x, só quando há confiança suficiente de dado).
/// Esse card existe só pra deixar visível quando/quanto isso está
/// acontecendo, já que a quantidade sugerida sozinha não conta essa
/// história. Só aparece quando o sinal é confiável e relevante (>=5%) —
/// testado com dado real em 22/09 (loja em queda de ~24,5% sobre a média
/// das últimas 12 semanas, não crescimento).
class _CardCrescimento extends StatefulWidget {
  const _CardCrescimento();

  @override
  State<_CardCrescimento> createState() => _CardCrescimentoState();
}

class _CardCrescimentoState extends State<_CardCrescimento> {
  bool _carregando = true;
  double? _variacaoPct;
  double? _multiplicador;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    try {
      final resultado = await Supabase.instance.client
          .rpc('indice_crescimento_loja', params: {'p_empresa_id': empresaId, 'p_dias_analise': 30});
      if (!mounted) return;
      final linha = (resultado as List).cast<Map<String, dynamic>>().firstOrNull;
      final confiavel = linha?['confiavel'] as bool? ?? false;
      final variacao = (linha?['variacao_pct'] as num?)?.toDouble();
      setState(() {
        // Só relevante o suficiente pra mostrar: sinal confiável e >=5% de
        // variação (abaixo disso é ruído semanal normal, não tendência).
        _variacaoPct = (confiavel && variacao != null && variacao.abs() >= 5) ? variacao : null;
        _multiplicador = (linha?['multiplicador'] as num?)?.toDouble();
        _carregando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _carregando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final variacao = _variacaoPct;
    if (_carregando || variacao == null) return const SizedBox.shrink();

    final subindo = variacao > 0;
    final multiplicador = _multiplicador ?? 1.0;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      color: (subindo ? Colors.green : Colors.orange).withValues(alpha: 0.12),
      child: ListTile(
        leading: Icon(
          subindo ? Icons.trending_up : Icons.trending_down,
          color: subindo ? Colors.green.shade700 : Colors.orange.shade800,
        ),
        title: Text(subindo ? 'Loja em tendência de crescimento' : 'Loja em tendência de queda'),
        subtitle: Text(
          'Vendas ${subindo ? 'subindo' : 'caindo'} ${variacao.abs().toStringAsFixed(1)}% em relação à média '
          'das últimas 12 semanas (regressão sobre a série semanal) — quantidades já ajustadas em '
          '${multiplicador.toStringAsFixed(2)}x automaticamente nesta sugestão.',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}

/// Aviso de sazonalidade comercial (Black Friday/fim de ano e outros picos
/// de calendário) pros próximos 3 meses — não muda a quantidade sugerida
/// sozinho (confiança ainda baixa/média com só ~2-3 anos de histórico),
/// só avisa pra você decidir reforçar o pedido manualmente. Melhora
/// sozinho conforme mais anos de dado real entram (RPC usa todo o
/// histórico disponível, sem janela fixa). Ver [[gestor_pedido_compra_fornecedor]].
class _CardSazonalidade extends StatefulWidget {
  const _CardSazonalidade();

  @override
  State<_CardSazonalidade> createState() => _CardSazonalidadeState();
}

class _CardSazonalidadeState extends State<_CardSazonalidade> {
  bool _carregando = true;
  List<Map<String, dynamic>> _indices = [];
  bool _expandido = false;

  static const _nomesConfianca = {
    'alta': 'confiança alta',
    'media': 'confiança média',
    'baixa': 'confiança baixa',
    'insuficiente': 'dado insuficiente',
  };

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<void> _carregar() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    try {
      final resultado = await Supabase.instance.client
          .rpc('indices_sazonais_categoria', params: {'p_empresa_id': empresaId, 'p_meses_futuros': 3});
      if (!mounted) return;
      final lista = (resultado as List).cast<Map<String, dynamic>>();
      // Só vale a pena mostrar alta esperada de verdade (índice > 1,3) e
      // com pelo menos algum dado (não "insuficiente") — o resto só
      // teria valor sem confiança nenhuma nele.
      lista.retainWhere((l) => (l['indice_medio'] as num) > 1.3 && l['confianca'] != 'insuficiente');
      setState(() {
        _indices = lista;
        _carregando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _carregando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_carregando || _indices.isEmpty) return const SizedBox.shrink();

    final porMes = <String, List<Map<String, dynamic>>>{};
    for (final i in _indices) {
      final mes = i['mes_nome'] as String;
      (porMes[mes] ??= []).add(i);
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      color: Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            leading: const Icon(Icons.calendar_month_outlined, color: Colors.deepPurple),
            title: const Text('Alta sazonal esperada nos próximos meses'),
            subtitle: Text('${_indices.length} categoria(s) com sinal — baseado no histórico real de vendas'),
            trailing: Icon(_expandido ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _expandido = !_expandido),
          ),
          if (_expandido)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final entry in porMes.entries) ...[
                    Text(entry.key, style: const TextStyle(fontWeight: FontWeight.bold)),
                    for (final i in entry.value)
                      Padding(
                        padding: const EdgeInsets.only(left: 8, top: 2, bottom: 2),
                        child: Text(
                          '• ${i['categoria']}: ${i['indice_medio']}× o normal '
                          '(${_nomesConfianca[i['confianca']] ?? i['confianca']}, ${i['anos_com_dado']} ano(s) de dado)',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    const SizedBox(height: 6),
                  ],
                  const Text(
                    'Isso não muda a quantidade sugerida sozinho — é só um aviso pra você reforçar o pedido se achar que vale.',
                    style: TextStyle(fontSize: 11, color: Colors.grey, fontStyle: FontStyle.italic),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _FiltrosAnalise extends StatelessWidget {
  final int diasAnalise;
  final int diasCobertura;
  final void Function(int diasAnalise, int diasCobertura) onAplicar;

  const _FiltrosAnalise({required this.diasAnalise, required this.diasCobertura, required this.onAplicar});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Análise: vendas dos últimos $diasAnalise dias, pedido pra durar $diasCobertura dias',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
          TextButton(
            onPressed: () async {
              final resultado = await showDialog<({int dias, int cobertura})>(
                context: context,
                builder: (ctx) => _DialogFiltros(diasAnalise: diasAnalise, diasCobertura: diasCobertura),
              );
              if (resultado != null) onAplicar(resultado.dias, resultado.cobertura);
            },
            child: const Text('Ajustar'),
          ),
        ],
      ),
    );
  }
}

class _DialogFiltros extends StatefulWidget {
  final int diasAnalise;
  final int diasCobertura;

  const _DialogFiltros({required this.diasAnalise, required this.diasCobertura});

  @override
  State<_DialogFiltros> createState() => _DialogFiltrosState();
}

class _DialogFiltrosState extends State<_DialogFiltros> {
  late final TextEditingController _analiseController;
  late final TextEditingController _coberturaController;

  @override
  void initState() {
    super.initState();
    _analiseController = TextEditingController(text: widget.diasAnalise.toString());
    _coberturaController = TextEditingController(text: widget.diasCobertura.toString());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ajustar análise'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _analiseController,
            decoration: const InputDecoration(labelText: 'Período de vendas analisado (dias)'),
            keyboardType: TextInputType.number,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _coberturaController,
            decoration: const InputDecoration(
              labelText: 'Cobertura desejada (dias)',
              helperText: 'Quanto tempo o pedido deve durar — nunca fica menor que o prazo de entrega do fornecedor.',
              helperMaxLines: 2,
            ),
            keyboardType: TextInputType.number,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        ElevatedButton(
          onPressed: () {
            Navigator.pop(
              context,
              (
                dias: int.tryParse(_analiseController.text) ?? widget.diasAnalise,
                cobertura: int.tryParse(_coberturaController.text) ?? widget.diasCobertura,
              ),
            );
          },
          child: const Text('Aplicar'),
        ),
      ],
    );
  }
}

/// Recolhido, mostra só o resumo (nome, prazo, itens, total) — expande pra
/// ver/editar os itens. Poucos fornecedores hoje ficam abertos por padrão
/// (igual sempre foi); conforme a lista de fornecedores cadastrados crescer,
/// nasce recolhido pra não virar uma rolagem gigante de cards grandes.
class _GrupoFornecedorCard extends StatelessWidget {
  final _GrupoFornecedor grupo;
  final bool criando;
  final bool expandidoPorPadrao;
  final bool porFabricante;
  final Set<String> trocandoPrincipalPara;
  final VoidCallback onMudou;
  final VoidCallback onAdicionarProduto;
  final VoidCallback onCriarPedido;
  final void Function(String vinculoId, String produtoId) onTornarPrincipal;
  final void Function(_ItemEditavel item, bool naoSugerir) onTirarDaSugestao;

  const _GrupoFornecedorCard({
    super.key,
    required this.grupo,
    required this.criando,
    required this.expandidoPorPadrao,
    required this.porFabricante,
    required this.trocandoPrincipalPara,
    required this.onMudou,
    required this.onAdicionarProduto,
    required this.onCriarPedido,
    required this.onTornarPrincipal,
    required this.onTirarDaSugestao,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final incluidos = grupo.itens.where((i) => i.incluido).length;
    final corUrgencia = switch (grupo.nivelUrgencia) {
      2 => colorScheme.error,
      1 => Colors.orange.shade700,
      _ => colorScheme.outlineVariant,
    };
    final origemPrazo = switch (grupo.prazoOrigem) {
      'real' => ' (medido)',
      'nota' => ' (estimado pela nota)',
      _ => '',
    };
    final rotuloPrazo = grupo.prazoEntregaDias == null
        ? 'prazo de entrega desconhecido'
        : 'entrega em ${grupo.prazoEntregaDias}d$origemPrazo';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: expandidoPorPadrao,
        leading: Icon(Icons.circle, size: 14, color: corUrgencia),
        title: Text(grupo.fornecedorNome, style: Theme.of(context).textTheme.titleMedium),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (grupo.nivelUrgencia > 0)
              Text(
                [
                  if (grupo.qtdEmFalta > 0)
                    '${grupo.qtdEmFalta} em falta (~R\$ ${grupo.vendaParadaPorDia.toStringAsFixed(0)}/dia parado)',
                  if (grupo.qtdAcabaAntesDeChegar > 0)
                    '${grupo.qtdAcabaAntesDeChegar} acaba${grupo.qtdAcabaAntesDeChegar > 1 ? 'm' : ''} antes de chegar',
                ].join(' · '),
                style: TextStyle(color: corUrgencia, fontWeight: FontWeight.w600, fontSize: 12.5),
              ),
            Text(
              '${grupo.itens.length} ite${grupo.itens.length == 1 ? 'm' : 'ns'}'
              '${grupo.qtdEmObservacao > 0 ? ' (${grupo.qtdEmObservacao} em observação)' : ''} · $rotuloPrazo'
              ' · Pedido R\$ ${grupo.total.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 12.5,
                color: grupo.prazoEntregaDias == null ? Colors.orange.shade800 : null,
              ),
            ),
          ],
        ),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        children: [
          _ListaItensFornecedor(
            grupo: grupo,
            porFabricante: porFabricante,
            onMudou: onMudou,
            trocandoPrincipalPara: trocandoPrincipalPara,
            onTornarPrincipal: onTornarPrincipal,
            onTirarDaSugestao: onTirarDaSugestao,
          ),
          TextButton.icon(
            onPressed: onAdicionarProduto,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Adicionar produto'),
          ),
          if (grupo.tambemDisponiveis.isNotEmpty) ...[
            const Divider(),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                'Também vende (comparar preço)',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
            for (final tb in grupo.tambemDisponiveis)
              _LinhaTambemDisponivel(
                item: tb,
                trocando: trocandoPrincipalPara.contains(tb.vinculoId),
                onTornarPrincipal: tb.vinculoId.isEmpty ? null : () => onTornarPrincipal(tb.vinculoId, tb.produtoId),
              ),
          ],
          const Divider(),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Total: R\$ ${grupo.total.toStringAsFixed(2)} ($incluidos itens)',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    if (grupo.valorMinimoPedido != null)
                      Text(
                        grupo.atingiuMinimo
                            ? 'Mínimo de R\$ ${grupo.valorMinimoPedido!.toStringAsFixed(2)} atingido'
                            : 'Faltam R\$ ${(grupo.valorMinimoPedido! - grupo.total).toStringAsFixed(2)} pro mínimo de R\$ ${grupo.valorMinimoPedido!.toStringAsFixed(2)}',
                        style: TextStyle(
                          fontSize: 12,
                          color: grupo.atingiuMinimo ? Colors.green.shade700 : colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
              ElevatedButton(
                onPressed: (criando || incluidos == 0) ? null : onCriarPedido,
                child: criando
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Criar pedido'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Linha compacta e só de leitura — produto que ESSE fornecedor também
/// vende, mas que está sendo comprado de outro. Sem checkbox/quantidade de
/// propósito (ver comentário em `_montarGrupos`), só "Tornar principal".
class _LinhaTambemDisponivel extends StatelessWidget {
  final _TambemDisponivel item;
  final bool trocando;
  final VoidCallback? onTornarPrincipal;

  const _LinhaTambemDisponivel({required this.item, required this.trocando, required this.onTornarPrincipal});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.produtoNome, style: const TextStyle(fontSize: 13)),
                Text(
                  'R\$${item.custoUnitario.toStringAsFixed(2)}/un'
                  '${item.prazoEntregaDias != null ? ' · entrega em ${item.prazoEntregaDias}d' : ''}'
                  ' — hoje comprado de ${item.fornecedorEscolhidoNome} '
                  '(R\$${item.custoEscolhidoAtual.toStringAsFixed(2)}${item.prazoEscolhidoAtual != null ? ', ${item.prazoEscolhidoAtual}d' : ''})',
                  style: TextStyle(
                    fontSize: 11,
                    color: item.maisBarato ? Colors.blue.shade700 : colorScheme.onSurfaceVariant,
                    fontWeight: item.maisBarato ? FontWeight.w600 : null,
                  ),
                ),
                if (item.maisBarato && item.margemAtual != null && item.margemAqui != null)
                  Text(
                    'margem sobe de ${(item.margemAtual! * 100).toStringAsFixed(0)}% '
                    'pra ${(item.margemAqui! * 100).toStringAsFixed(0)}% (mesmo preço de venda)',
                    style: TextStyle(fontSize: 11, color: Colors.blue.shade700, fontWeight: FontWeight.w600),
                  ),
              ],
            ),
          ),
          trocando
              ? const Padding(
                  padding: EdgeInsets.all(8),
                  child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              : TextButton(
                  onPressed: onTornarPrincipal,
                  child: const Text('Tornar principal', style: TextStyle(fontSize: 12)),
                ),
        ],
      ),
    );
  }
}

/// Itens de um fornecedor: busca própria (nome, fabricante ou código no
/// fornecedor) e, no modo "Fabricante", agrupados por fabricante em ordem
/// alfabética — igual catálogo de distribuidora — com quantos estão em
/// falta em cada um, pra urgência não sumir. No modo "Urgência", a ordem de
/// sempre (em falta primeiro).
class _ListaItensFornecedor extends StatefulWidget {
  final _GrupoFornecedor grupo;
  final bool porFabricante;
  final VoidCallback onMudou;
  final Set<String> trocandoPrincipalPara;
  final void Function(String vinculoId, String produtoId) onTornarPrincipal;
  final void Function(_ItemEditavel item, bool naoSugerir) onTirarDaSugestao;

  const _ListaItensFornecedor({
    required this.grupo,
    required this.porFabricante,
    required this.onMudou,
    required this.trocandoPrincipalPara,
    required this.onTornarPrincipal,
    required this.onTirarDaSugestao,
  });

  @override
  State<_ListaItensFornecedor> createState() => _ListaItensFornecedorState();
}

/// Cabeçalho de um fabricante dentro da lista do fornecedor.
class _CabecalhoFabricante {
  final String nome;
  final List<_ItemEditavel> itens;
  const _CabecalhoFabricante(this.nome, this.itens);

  int get quantidade => itens.length;
  int get emFalta => itens.where((i) => i.emFalta).length;

  /// true = todos no pedido, false = nenhum, null = alguns (tri-state).
  bool? get marcados {
    final incluidos = itens.where((i) => i.incluido).length;
    if (incluidos == 0) return false;
    return incluidos == itens.length ? true : null;
  }
}

class _ListaItensFornecedorState extends State<_ListaItensFornecedor> {
  /// Acima desse tamanho, `_LinhaItem` (altura variável: alternativas,
  /// variação de custo, faixa de desconto) para de ser construído tudo de
  /// uma vez dentro do `ExpansionTile` — um fornecedor com centenas de itens
  /// travaria a UI no frame em que o card expande.
  static const _limiteListaSolta = 30;
  static const _semFabricante = 'Sem fabricante cadastrado';

  String _busca = '';

  /// Fabricantes recolhidos (só o cabeçalho aparece). Nascem todos
  /// recolhidos ao abrir o fornecedor (pedido do usuário 09/10). Buscando,
  /// tudo abre — senão o resultado ficaria escondido.
  final Set<String> _recolhidos = {};

  @override
  void initState() {
    super.initState();
    _recolherTodos();
  }

  @override
  void didUpdateWidget(covariant _ListaItensFornecedor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.porFabricante && !oldWidget.porFabricante) _recolherTodos();
  }

  void _recolherTodos() => _recolhidos.addAll(widget.grupo.itens.map(_fabricante));

  /// Grupo do item: "Fabricante · Marca" quando a marca é diferente do
  /// fabricante (PremieRpet · Golden / PremieRpet · Premier), senão só o
  /// que tiver.
  String _fabricante(_ItemEditavel i) {
    final f = i.fabricante?.trim() ?? '';
    final m = i.marca?.trim() ?? '';
    if (f.isNotEmpty && m.isNotEmpty && m.toLowerCase() != f.toLowerCase()) return '$f · $m';
    if (f.isNotEmpty) return f;
    if (m.isNotEmpty) return m;
    return _semFabricante;
  }

  /// Lista achatada: _CabecalhoFabricante ou _ItemEditavel.
  List<Object> _entradas() {
    final termo = _busca.trim().toLowerCase();
    var itens = widget.grupo.itens.where((i) {
      if (termo.isEmpty) return true;
      // Mesma busca de produto do resto do app: "premier" não traz a Golden
      // (nome termina em "– PremieRpet"); "premierpet" traz o fabricante todo.
      return produtoBateBusca(i.produtoNome, termo, marca: i.marca, fabricante: i.fabricante) ||
          (i.codigoFornecedor?.toLowerCase().contains(termo) ?? false);
    }).toList();
    if (!widget.porFabricante) return itens;

    int compararFabricante(String a, String b) {
      // "Sem fabricante" sempre por último.
      if (a == _semFabricante) return b == _semFabricante ? 0 : 1;
      if (b == _semFabricante) return -1;
      return a.toLowerCase().compareTo(b.toLowerCase());
    }

    itens = [...itens]..sort((a, b) {
        final f = compararFabricante(_fabricante(a), _fabricante(b));
        return f != 0 ? f : a.produtoNome.toLowerCase().compareTo(b.produtoNome.toLowerCase());
      });
    final entradas = <Object>[];
    String? atual;
    for (final item in itens) {
      final fabricante = _fabricante(item);
      if (fabricante != atual) {
        final doFabricante = itens.where((i) => _fabricante(i) == fabricante).toList();
        entradas.add(_CabecalhoFabricante(fabricante, doFabricante));
        atual = fabricante;
      }
      if (termo.isEmpty && _recolhidos.contains(fabricante)) continue;
      entradas.add(item);
    }
    return entradas;
  }

  Widget _construir(Object entrada) {
    if (entrada is _CabecalhoFabricante) {
      final colorScheme = Theme.of(context).colorScheme;
      final recolhido = _busca.trim().isEmpty && _recolhidos.contains(entrada.nome);
      return InkWell(
        onTap: () => setState(() {
          if (!_recolhidos.remove(entrada.nome)) _recolhidos.add(entrada.nome);
        }),
        child: Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Row(
            children: [
              Icon(recolhido ? Icons.chevron_right : Icons.expand_more, size: 18, color: colorScheme.primary),
              Checkbox(
                tristate: true,
                value: entrada.marcados,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (_) {
                  // Algum desmarcado → marca todos; todos marcados → desmarca todos.
                  final marcar = entrada.marcados != true;
                  setState(() {
                    for (final i in entrada.itens) {
                      i.incluido = marcar;
                    }
                  });
                  widget.onMudou();
                },
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: '${entrada.nome} (${entrada.quantidade})',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: colorScheme.primary),
                    children: [
                      if (entrada.emFalta > 0)
                        TextSpan(text: ' · ${entrada.emFalta} em falta', style: TextStyle(color: colorScheme.error)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final item = entrada as _ItemEditavel;
    return _LinhaItem(
      key: ValueKey(item.produtoId),
      item: item,
      onMudou: widget.onMudou,
      trocandoPrincipalPara: widget.trocandoPrincipalPara,
      onTornarPrincipal: widget.onTornarPrincipal,
      onTirarDaSugestao: widget.onTirarDaSugestao,
    );
  }

  @override
  Widget build(BuildContext context) {
    final entradas = _entradas();
    final fabricantes = widget.grupo.itens.map(_fabricante).toSet();
    final todosRecolhidos = fabricantes.isNotEmpty && _recolhidos.containsAll(fabricantes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.porFabricante && fabricantes.length > 1 && _busca.trim().isEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => setState(() {
                if (todosRecolhidos) {
                  _recolhidos.clear();
                } else {
                  _recolhidos.addAll(fabricantes);
                }
              }),
              icon: Icon(todosRecolhidos ? Icons.unfold_more : Icons.unfold_less, size: 16),
              label: Text(todosRecolhidos ? 'Expandir todos' : 'Recolher todos', style: const TextStyle(fontSize: 12)),
            ),
          ),
        if (widget.grupo.itens.length > 8)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: TextField(
              decoration: const InputDecoration(
                hintText: 'Buscar produto, fabricante ou código...',
                prefixIcon: Icon(Icons.search, size: 18),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _busca = v),
            ),
          ),
        if (entradas.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('Nenhum produto encontrado.', style: TextStyle(fontSize: 12.5)),
          )
        else if (widget.grupo.itens.length <= _limiteListaSolta)
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final e in entradas) _construir(e)])
        else
          SizedBox(
            height: 420,
            child: ListView.builder(itemCount: entradas.length, itemBuilder: (context, index) => _construir(entradas[index])),
          ),
      ],
    );
  }
}

class _LinhaItem extends StatefulWidget {
  final _ItemEditavel item;
  final VoidCallback onMudou;
  final Set<String> trocandoPrincipalPara;
  final void Function(String vinculoId, String produtoId) onTornarPrincipal;
  final void Function(_ItemEditavel item, bool naoSugerir) onTirarDaSugestao;

  const _LinhaItem({
    super.key,
    required this.item,
    required this.onMudou,
    required this.trocandoPrincipalPara,
    required this.onTornarPrincipal,
    required this.onTirarDaSugestao,
  });

  @override
  State<_LinhaItem> createState() => _LinhaItemState();
}

class _LinhaItemState extends State<_LinhaItem> {
  late final TextEditingController _qtdController;
  /// Link do anúncio (marketplace) — local porque o vínculo é imutável e
  /// salvar o link não deve recarregar a sugestão inteira.
  String? _link;

  @override
  void initState() {
    super.initState();
    _qtdController = TextEditingController(text: widget.item.quantidadePedida.toString());
    _link = widget.item.vinculo?.linkAnuncio;
  }

  bool get _temLink => _link != null && _link!.trim().isNotEmpty;

  Future<void> _abrir(Uri uri) async {
    final ok = await BuscaMarketplace.abrir(uri);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Não consegui abrir o link.')));
    }
  }

  Future<void> _editarLink() async {
    final vinculoId = widget.item.vinculo?.id;
    if (vinculoId == null) return;
    final controller = TextEditingController(text: _link ?? '');
    final novo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Link do anúncio'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: 'Cole o link da Shopee, Mercado Livre...'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(ctx, controller.text), child: const Text('Salvar')),
        ],
      ),
    );
    controller.dispose();
    if (novo == null) return;
    try {
      await ProdutoFornecedorRepository().definirLinkAnuncio(vinculoId, novo);
      if (!mounted) return;
      setState(() => _link = novo.trim());
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(novo.trim().isEmpty ? 'Link apagado.' : 'Link do anúncio salvo.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Não consegui salvar o link: $e')));
    }
  }

  void _menu(String opcao) {
    final item = widget.item;
    switch (opcao) {
      case 'anuncio':
        final u = Uri.tryParse(_link!.trim());
        if (u != null) _abrir(u.hasScheme ? u : Uri.parse('https://${_link!.trim()}'));
      case 'link':
        _editarLink();
      case 'shopee':
        _abrir(BuscaMarketplace.shopee(item.produtoNome));
      case 'ml':
        _abrir(BuscaMarketplace.mercadoLivre(item.produtoNome));
      case 'pausar':
        widget.onTirarDaSugestao(item, false);
      case 'nao_sugerir':
        widget.onTirarDaSugestao(item, true);
    }
  }

  @override
  void dispose() {
    _qtdController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final proxima = item.proximaFaixa;
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                value: item.incluido,
                onChanged: (v) {
                  setState(() => item.incluido = v ?? true);
                  widget.onMudou();
                },
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.produtoNome, style: item.incluido ? null : TextStyle(color: colorScheme.onSurfaceVariant)),
                    if (item.codigoFornecedor != null)
                      Text('Cód. no fornecedor: ${item.codigoFornecedor}',
                          style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                  ],
                ),
              ),
              SizedBox(
                width: 64,
                child: TextField(
                  controller: _qtdController,
                  enabled: item.incluido,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(vertical: 8)),
                  onChanged: (v) {
                    item.quantidadePedida = int.tryParse(v) ?? 0;
                    setState(() {});
                    widget.onMudou();
                  },
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 76,
                child: Text('R\$${item.subtotal.toStringAsFixed(2)}', textAlign: TextAlign.right),
              ),
              PopupMenuButton<String>(
                tooltip: 'Mais opções',
                icon: Icon(_temLink ? Icons.link : Icons.more_vert, size: 18),
                padding: EdgeInsets.zero,
                onSelected: _menu,
                itemBuilder: (_) => [
                  if (_temLink) const PopupMenuItem(value: 'anuncio', child: Text('Abrir anúncio salvo')),
                  if (item.vinculo?.id != null)
                    PopupMenuItem(value: 'link', child: Text(_temLink ? 'Trocar link do anúncio' : 'Salvar link do anúncio')),
                  const PopupMenuItem(value: 'shopee', child: Text('Menor preço na Shopee')),
                  const PopupMenuItem(value: 'ml', child: Text('Menor preço no Mercado Livre (frete grátis)')),
                  const PopupMenuDivider(),
                  const PopupMenuItem(value: 'pausar', child: Text('Pausar sugestão por 30 dias')),
                  const PopupMenuItem(value: 'nao_sugerir', child: Text('Não sugerir mais este produto')),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 40),
            child: Text(
              [
                'Estoque atual: ${item.estoqueAtual}un',
                if (item.diasAnalise != null)
                  item.vendasPeriodo > 0
                      ? 'Vendeu ${_formatarQtd(item.vendasPeriodo)}un em ${item.diasAnalise}d '
                          '(${item.pedidosPeriodo} pedido${item.pedidosPeriodo == 1 ? '' : 's'})'
                      : 'Sem venda em ${item.diasAnalise}d',
                if (item.quantidadeACaminho > 0) 'A caminho: ${item.quantidadeACaminho}un (já descontado)',
                if (item.quantidadeSugerida != null && item.quantidadeSugerida != item.quantidadePedida)
                  'Sugerido: ${item.quantidadeSugerida}un',
              ].join(' · '),
              style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant),
            ),
          ),
          if (item.faltaPeloRitmoDoPeriodo != null)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                'No ritmo dos últimos ${item.diasAnalise}d, faltam ~${item.faltaPeloRitmoDoPeriodo}un '
                'pra durar ${item.diasCobertura}d',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.orange.shade800),
              ),
            ),
          if (item.emFalta || item.acabaAntesDeChegar)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                item.emFalta
                    ? 'Em falta — ~R\$${item.vendaParadaPorDia.toStringAsFixed(2)}/dia de venda parada'
                    : 'Acaba em ~${item.diasDeEstoque!.toStringAsFixed(0)}d, entrega em ${item.prazoFornecedorAtual}d',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: item.emFalta ? colorScheme.error : Colors.orange.shade800,
                ),
              ),
            ),
          if (item.emObservacao)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                '🔍 Em observação — '
                '${item.diasComEstoque3Meses >= 30 ? '${item.vendas3Meses == 0 ? 'nenhuma venda' : '1 venda'} em 3 meses, '
                    'com estoque em ${item.diasComEstoque3Meses} dias' : '${item.vendas12Meses == 0 ? 'nenhuma venda' : '1 venda'} em 12 meses'}'
                '${item.ultimaVenda != null ? ' (última em ${_formatarDataCurta(item.ultimaVenda!)})' : ''}. '
                'Não sugerido nem pelo estoque mínimo: veja se é falta de procura, preço ou exposição — '
                'ou use ⋮ pra não sugerir mais.',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.purple.shade700),
              ),
            )
          else if (item.estoqueMinimoEfetivo < item.estoqueMinimoCadastrado)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                'Estoque mínimo ajustado pela venda: ${item.estoqueMinimoCadastrado} → ${item.estoqueMinimoEfetivo}',
                style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant),
              ),
            ),
          if (item.diasSemEstoque > 0 && !item.emObservacao)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                'Ficou ${item.diasSemEstoque} dia${item.diasSemEstoque > 1 ? 's' : ''} sem estoque — média de venda '
                'conta só os dias com estoque (${item.vendaMediaDiaria.toStringAsFixed(2)}/dia)',
                style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant),
              ),
            ),
          if (proxima != null)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                'Peça mais ${proxima.unidadesFaltando}un e economize R\$${proxima.economiaPorUnidade.toStringAsFixed(2)}/un',
                style: TextStyle(fontSize: 11, color: Colors.green.shade700, fontWeight: FontWeight.w600),
              ),
            ),
          if (item.variacaoVsUltimaCompra != null)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                item.variacaoVsUltimaCompra! > 0
                    ? '⚠ +${(item.variacaoVsUltimaCompra! * 100).toStringAsFixed(0)}% vs última compra (R\$${item.ultimaCompra!.custoUnitario.toStringAsFixed(2)} via ${item.ultimaCompra!.fornecedorNome}, ${_formatarDataCurta(item.ultimaCompra!.dataEntrada)})'
                    : '${(item.variacaoVsUltimaCompra!.abs() * 100).toStringAsFixed(0)}% mais barato que a última compra (R\$${item.ultimaCompra!.custoUnitario.toStringAsFixed(2)})',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: item.variacaoVsUltimaCompra! > 0.1 ? FontWeight.w600 : FontWeight.normal,
                  color: item.variacaoVsUltimaCompra! > 0.1
                      ? colorScheme.error
                      : (item.variacaoVsUltimaCompra! > 0 ? Colors.orange.shade800 : Colors.green.shade700),
                ),
              ),
            ),
          if (item.alternativaMaisBarata != null)
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      _textoAlternativa(item.alternativaMaisBarata!, item),
                      style: TextStyle(fontSize: 11, color: Colors.blue.shade700),
                    ),
                  ),
                  if (widget.trocandoPrincipalPara.contains(item.alternativaMaisBarata!.vinculoId))
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  else if (item.alternativaMaisBarata!.vinculoId.isNotEmpty)
                    TextButton(
                      onPressed: () =>
                          widget.onTornarPrincipal(item.alternativaMaisBarata!.vinculoId, item.produtoId),
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 28)),
                      child: const Text('Trocar', style: TextStyle(fontSize: 11)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Compara não só preço, também prazo de entrega (custo total, não só
  /// unitário — ver [[gestor_pedido_compra_fornecedor]]) — avisa o
  /// trade-off quando a alternativa mais barata também demora mais, em vez
  /// de só gritar "mais barato" e esconder a contrapartida. Quando tem
  /// preço de venda cadastrado, também mostra o que essa troca faria com a
  /// margem — é isso que fecha o ciclo "comprei melhor -> posso vender
  /// melhor" que o usuário descreveu.
  String _textoAlternativa(_AlternativaFornecedor alt, _ItemEditavel item) {
    final prazoAtual = item.prazoFornecedorAtual;
    var texto = '💡 ${alt.fornecedorNome} vende por R\$${alt.custoUnitario.toStringAsFixed(2)} (mais barato)';
    if (alt.prazoEntregaDias != null && prazoAtual != null) {
      texto = alt.prazoEntregaDias! > prazoAtual
          ? '$texto, mas entrega em ${alt.prazoEntregaDias}d (em vez de ${prazoAtual}d)'
          : '$texto, entrega em ${alt.prazoEntregaDias}d';
    }
    final preco = item.precoVenda;
    final margemAtual = item.margemAtual;
    if (preco != null && preco > 0 && margemAtual != null) {
      final margemNova = (preco - alt.custoUnitario) / preco;
      texto = '$texto — margem sobe de ${(margemAtual * 100).toStringAsFixed(0)}% '
          'pra ${(margemNova * 100).toStringAsFixed(0)}% (mesmo preço de venda)';
    }
    return texto;
  }
}

