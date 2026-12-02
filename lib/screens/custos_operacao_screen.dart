import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../providers/auth_provider.dart';
import '../widgets/metric_card.dart';
import 'despesas_screen.dart';

final _moeda = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

/// Visão única de "quanto custa manter tudo rodando + quanto sobra de
/// verdade": junta despesas fixas recorrentes (hospedagem, Supabase,
/// domínio — cadastradas em Despesas, categoria "Infraestrutura/Tecnologia")
/// com os custos variáveis por venda já calculados hoje (comissão de
/// marketplace, maquininha, embalagem, entrega própria — ver
/// CustosOperacionaisScreen) num único lucro líquido real do período. Antes
/// disso não existia nenhuma tela agregada — só por venda individual, em
/// venda_detalhes_screen.dart.
class CustosOperacaoScreen extends StatefulWidget {
  const CustosOperacaoScreen({super.key});

  @override
  State<CustosOperacaoScreen> createState() => _CustosOperacaoScreenState();
}

class _CustosOperacaoScreenState extends State<CustosOperacaoScreen> {
  late DateTimeRange _periodo;
  String _filtroRotulo = 'Este mês';

  bool _carregando = true;
  String? _erro;

  double _faturamento = 0;
  double _lucroBruto = 0;
  double _custoEmbalagem = 0;
  double _custoMaquininha = 0;
  double _custoEntrega = 0;
  double _custoComissao = 0;
  double _custoImposto = 0;
  double _totalDespesasFixas = 0;
  double _despesasRecorrentes = 0;
  double _despesasUnicas = 0;
  String _mesesDespesas = '';
  double _lucroLiquidoReal = 0;

  List<Map<String, dynamic>> _despesasDetalhe = [];

  int? _bancoBytes;

  // Supabase Free = 500MB de banco incluso. Não há onde ler "qual plano a
  // empresa está" hoje — se migrar pro Pro (8GB), atualizar esse valor aqui.
  static const _limiteBancoBytesFree = 500 * 1024 * 1024;

  @override
  void initState() {
    super.initState();
    final hoje = DateTime.now();
    _periodo = DateTimeRange(start: DateTime(hoje.year, hoje.month, 1), end: hoje);
    _carregar();
  }

  Future<void> _carregar() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    setState(() {
      _carregando = true;
      _erro = null;
    });
    try {
      final supabase = Supabase.instance.client;
      final resumo = await supabase.rpc('obter_resumo_custos_operacao', params: {
        'p_empresa_id': empresaId,
        'p_data_inicio': _periodo.start.toIso8601String().split('T').first,
        'p_data_fim': _periodo.end.toIso8601String().split('T').first,
      });
      final linha = (resumo as List).first as Map<String, dynamic>;

      // Item a item do que entra em "despesas" (mesmo filtro e meses do resumo).
      final detalhe = await supabase.rpc('listar_despesas_custos_operacao', params: {
        'p_empresa_id': empresaId,
        'p_data_inicio': _periodo.start.toIso8601String().split('T').first,
        'p_data_fim': _periodo.end.toIso8601String().split('T').first,
      });
      final despesasDetalhe = (detalhe as List)
          .cast<Map<String, dynamic>>()
          .where((d) => (d['valor'] as num) > 0)
          .toList();

      final banco = await supabase.rpc('obter_tamanho_banco');
      final bancoLinha = (banco as List).first as Map<String, dynamic>;

      if (!mounted) return;
      setState(() {
        _faturamento = (linha['faturamento'] as num).toDouble();
        _lucroBruto = (linha['lucro_bruto'] as num).toDouble();
        _custoEmbalagem = (linha['custo_embalagem'] as num).toDouble();
        _custoMaquininha = (linha['custo_maquininha'] as num).toDouble();
        _custoEntrega = (linha['custo_entrega'] as num).toDouble();
        _custoComissao = (linha['custo_comissao_marketplace'] as num).toDouble();
        _custoImposto = ((linha['custo_imposto'] as num?) ?? 0).toDouble();
        _totalDespesasFixas = (linha['total_despesas_fixas'] as num).toDouble();
        _despesasRecorrentes = ((linha['total_despesas_recorrentes'] as num?) ?? _totalDespesasFixas).toDouble();
        _despesasUnicas = ((linha['total_despesas_unicas'] as num?) ?? 0).toDouble();
        _mesesDespesas = _rotuloMeses(linha['despesas_inicio'] as String?, linha['despesas_fim'] as String?);
        _lucroLiquidoReal = (linha['lucro_liquido_real'] as num).toDouble();
        _despesasDetalhe = despesasDetalhe;
        _bancoBytes = (bancoLinha['bytes'] as num).toInt();
        _carregando = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _erro = 'Não foi possível carregar os custos. Tente de novo.';
        _carregando = false;
      });
    }
  }

  Future<void> _escolherPeriodo(String rotulo) async {
    final hoje = DateTime.now();
    DateTimeRange novoPeriodo;
    switch (rotulo) {
      case 'Este mês':
        novoPeriodo = DateTimeRange(start: DateTime(hoje.year, hoje.month, 1), end: hoje);
        break;
      case 'Mês passado':
        novoPeriodo = DateTimeRange(start: DateTime(hoje.year, hoje.month - 1, 1), end: DateTime(hoje.year, hoje.month, 0));
        break;
      case 'Personalizado':
        final escolhido = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: hoje,
          initialDateRange: _periodo,
        );
        if (escolhido == null) return;
        novoPeriodo = escolhido;
        break;
      default:
        return;
    }
    setState(() {
      _periodo = novoPeriodo;
      _filtroRotulo = rotulo;
    });
    _carregar();
  }

  /// "dez/2026" ou "nov/2026 a dez/2026" — as despesas contam pelos meses
  /// inteiros que o período toca (obter_resumo_custos_operacao).
  String _rotuloMeses(String? inicio, String? fim) {
    if (inicio == null || fim == null) return '';
    // Sem DateFormat('MMM', 'pt_BR'): o app não inicializa o locale.
    const meses = ['jan', 'fev', 'mar', 'abr', 'mai', 'jun', 'jul', 'ago', 'set', 'out', 'nov', 'dez'];
    String f(String iso) {
      final d = DateTime.parse(iso);
      return '${meses[d.month - 1]}/${d.year}';
    }
    final a = f(inicio);
    final b = f(fim);
    return a == b ? a : '$a a $b';
  }

  double get _totalCustosVariaveis => _custoEmbalagem + _custoMaquininha + _custoEntrega + _custoComissao + _custoImposto;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Custos da Operação')),
      body: _carregando
          ? const Center(child: CircularProgressIndicator())
          : _erro != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_erro!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _carregar, child: const Text('Tentar de novo')),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _carregar,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      _seletorPeriodo(),
                      const SizedBox(height: 16),
                      _cardLucroLiquido(colorScheme),
                      const SizedBox(height: 20),
                      Text('No período', style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      MetricGrid(
                        cartoes: [
                          MetricCard(
                            icone: Icons.point_of_sale_outlined,
                            titulo: 'Faturamento',
                            valor: _moeda.format(_faturamento),
                          ),
                          MetricCard(
                            icone: Icons.trending_up,
                            titulo: 'Lucro bruto',
                            valor: _moeda.format(_lucroBruto),
                            subtitulo: 'Antes dos custos operacionais',
                          ),
                          MetricCard(
                            icone: Icons.receipt_long_outlined,
                            titulo: 'Custos variáveis',
                            valor: _moeda.format(_totalCustosVariaveis),
                            subtitulo: 'Comissão, maquininha, embalagem, entrega',
                            corIcone: Colors.orange,
                          ),
                          MetricCard(
                            icone: Icons.autorenew,
                            titulo: 'Despesas que se repetem',
                            valor: _moeda.format(_despesasRecorrentes),
                            subtitulo: 'Todo mês · $_mesesDespesas',
                            corIcone: Colors.orange,
                          ),
                          MetricCard(
                            icone: Icons.looks_one_outlined,
                            titulo: 'Despesas pagas uma vez',
                            valor: _moeda.format(_despesasUnicas),
                            subtitulo: 'Só neste período · $_mesesDespesas',
                            corIcone: Colors.deepOrange,
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      _cardBreakdownVariaveis(),
                      const SizedBox(height: 16),
                      _cardDespesasDetalhadas(),
                      const SizedBox(height: 16),
                      _cardUsoBanco(),
                    ],
                  ),
                ),
    );
  }

  Widget _seletorPeriodo() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: ['Este mês', 'Mês passado', 'Personalizado'].map((rotulo) {
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(rotulo, style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              selected: _filtroRotulo == rotulo,
              onSelected: (_) => _escolherPeriodo(rotulo),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _cardLucroLiquido(ColorScheme colorScheme) {
    final positivo = _lucroLiquidoReal >= 0;
    final cor = positivo ? Colors.green : Colors.red;
    return Card(
      color: cor.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(positivo ? Icons.check_circle_outline : Icons.warning_amber_outlined, color: cor),
                const SizedBox(width: 8),
                Text('Lucro líquido real', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _moeda.format(_lucroLiquidoReal),
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800, color: cor),
            ),
            const SizedBox(height: 4),
            Text(
              'Vendas do período − custo do produto − custos variáveis − despesas do mês inteiro ($_mesesDespesas: ${_moeda.format(_totalDespesasFixas)})',
              style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cardBreakdownVariaveis() {
    final itens = [
      ('Comissão de marketplace', _custoComissao),
      ('Imposto sobre as vendas', _custoImposto),
      ('Taxa de maquininha', _custoMaquininha),
      ('Embalagem', _custoEmbalagem),
      ('Entrega própria', _custoEntrega),
    ];
    final total = _totalCustosVariaveis;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Custos variáveis por venda', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              'Configurados em Configurações > Custos Operacionais',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 12),
            if (total <= 0)
              Text('Nenhum custo variável no período.', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
            else
              ...itens.where((i) => i.$2 > 0).map((item) {
                final pct = total > 0 ? (item.$2 / total * 100) : 0.0;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(child: Text(item.$1)),
                          Text('${_moeda.format(item.$2)} (${pct.toStringAsFixed(0)}%)', style: const TextStyle(fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: (pct / 100).clamp(0, 1),
                          minHeight: 6,
                          backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                          color: Colors.orange,
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  /// De onde vem cada real de despesa: duas seções (se repetem × pagas uma
  /// vez), cada uma agrupada por categoria com subtotal e item a item.
  Widget _cardDespesasDetalhadas() {
    final cinza = Theme.of(context).colorScheme.onSurfaceVariant;
    final recorrentes = _despesasDetalhe.where((d) => d['se_repete'] == true).toList();
    final unicas = _despesasDetalhe.where((d) => d['se_repete'] != true).toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text('De onde vêm as despesas', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                ),
                TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const DespesasScreen(apenasPendentes: false)),
                  ).then((_) => _carregar()),
                  child: const Text('Gerenciar'),
                ),
              ],
            ),
            Text(
              'Mês inteiro ($_mesesDespesas). Compras de mercadoria e o DAS não entram aqui: já saem do lucro de cada venda.',
              style: TextStyle(color: cinza, fontSize: 12),
            ),
            const SizedBox(height: 12),
            if (_despesasDetalhe.isEmpty)
              Text('Nenhuma despesa no período.', style: TextStyle(color: cinza))
            else ...[
              _secaoDespesas('Se repetem todo mês', Icons.autorenew, Colors.orange, recorrentes),
              const SizedBox(height: 16),
              _secaoDespesas('Pagas uma vez', Icons.looks_one_outlined, Colors.deepOrange, unicas),
            ],
          ],
        ),
      ),
    );
  }

  Widget _secaoDespesas(String titulo, IconData icone, Color cor, List<Map<String, dynamic>> itens) {
    final cinza = Theme.of(context).colorScheme.onSurfaceVariant;
    double soma(Iterable<Map<String, dynamic>> l) => l.fold(0.0, (t, d) => t + (d['valor'] as num).toDouble());
    final total = soma(itens);

    final porCategoria = <String, List<Map<String, dynamic>>>{};
    for (final d in itens) {
      porCategoria.putIfAbsent(d['categoria']?.toString() ?? 'Sem categoria', () => []).add(d);
    }
    final categorias = porCategoria.entries.toList()..sort((a, b) => soma(b.value).compareTo(soma(a.value)));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icone, size: 18, color: cor),
            const SizedBox(width: 6),
            Expanded(child: Text(titulo, style: const TextStyle(fontWeight: FontWeight.w700))),
            Text(_moeda.format(total), style: TextStyle(fontWeight: FontWeight.w800, color: cor)),
          ],
        ),
        const Divider(height: 12),
        if (itens.isEmpty)
          Text('Nenhuma.', style: TextStyle(color: cinza))
        else
          for (final cat in categorias) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 2),
              child: Row(
                children: [
                  Expanded(child: Text(cat.key, style: TextStyle(color: cinza, fontWeight: FontWeight.w600, fontSize: 12))),
                  Text(_moeda.format(soma(cat.value)), style: TextStyle(color: cinza, fontWeight: FontWeight.w600, fontSize: 12)),
                ],
              ),
            ),
            for (final d in (cat.value..sort((a, b) => (b['valor'] as num).compareTo(a['valor'] as num)))) _linhaDespesa(d),
          ],
      ],
    );
  }

  Widget _linhaDespesa(Map<String, dynamic> d) {
    final cinza = Theme.of(context).colorScheme.onSurfaceVariant;
    final valor = (d['valor'] as num).toDouble();
    final diluido = d['diluido'] == true;
    final paga = d['status'] == 'pago';
    final venc = DateTime.tryParse(d['data_vencimento']?.toString() ?? '');
    final vencTxt = venc == null ? '' : '${venc.day.toString().padLeft(2, '0')}/${venc.month.toString().padLeft(2, '0')}';
    final detalhe = diluido
        ? 'parte do mês de ${_moeda.format((d['valor_total'] as num).toDouble())} (dividido em meses)'
        : (paga ? 'pago' : 'vence $vencTxt');

    return Padding(
      padding: const EdgeInsets.only(left: 8, top: 3, bottom: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(d['descricao']?.toString() ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
                Text(detalhe, style: TextStyle(fontSize: 11, color: paga && !diluido ? Colors.green : cinza)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(_moeda.format(valor), style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _cardUsoBanco() {
    final bytes = _bancoBytes;
    final pct = bytes != null ? (bytes / _limiteBancoBytesFree * 100).clamp(0, 999) : 0.0;
    final alerta = pct >= 80;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Uso do banco de dados (Supabase)', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              'Plano Free hoje — 500MB inclusos. Se migrar pro Pro (8GB), o limite muda.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 12),
            if (bytes == null)
              Text('Não foi possível medir agora.', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
            else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_formatarBytes(bytes), style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${pct.toStringAsFixed(0)}% de 500MB', style: TextStyle(color: alerta ? Colors.red : null)),
                ],
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (pct / 100).clamp(0, 1),
                  minHeight: 6,
                  backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                  color: alerta ? Colors.red : Colors.green,
                ),
              ),
              if (alerta) ...[
                const SizedBox(height: 8),
                Text(
                  'Já passou de 80% do plano Free — considere migrar pro Pro antes de virar problema.',
                  style: TextStyle(color: Colors.red, fontSize: 12),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  String _formatarBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
