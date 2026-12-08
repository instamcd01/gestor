import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import '../providers/auth_provider.dart';

/// Domingo e feriado: o que muda sozinho no site/WhatsApp (prazo, taxa,
/// mínimo do frete grátis — aplica 00:05 e volta à meia-noite), o que está
/// valendo hoje e como fica o iFood (pré-configurações DOMINGO/FERIADO no
/// Portal + verificação automática do domingo).
class ModoDomingoFeriadoScreen extends StatefulWidget {
  const ModoDomingoFeriadoScreen({super.key});

  @override
  State<ModoDomingoFeriadoScreen> createState() => _ModoDomingoFeriadoScreenState();
}

class _ModoDomingoFeriadoScreenState extends State<ModoDomingoFeriadoScreen> {
  Map<String, dynamic>? _dados;
  final Map<String, Map<String, dynamic>> _perfis = {};
  bool _carregando = true;
  bool _salvando = false;
  bool _alterado = false;
  bool _ocupado = false;
  Map<String, dynamic>? _painel;
  String _perfilHoje = 'feriado';
  Timer? _timer;
  String? _erro;

  static const _padrao = {'ativo': true, 'prazo': 30, 'frete_gratis': 20, 'taxa_ate3km': 1, 'taxa_acima3km': 2};

  @override
  void initState() {
    super.initState();
    _carregar();
    _carregarPainel();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// [silencioso]: recarrega sem o carregando na tela toda e sem descartar
  /// mudanças de perfil ainda não salvas (usado depois dos interruptores).
  Future<void> _carregar({bool silencioso = false}) async {
    if (!silencioso) {
      setState(() {
        _carregando = true;
        _erro = null;
      });
    }
    try {
      final r = Map<String, dynamic>.from(await supabase.rpc('modo_domingo_feriado_resumo') as Map);
      final perfis = r['perfis'] == null ? <String, dynamic>{} : Map<String, dynamic>.from(r['perfis'] as Map);
      if (!(silencioso && _alterado)) {
        _perfis
          ..['domingo'] = Map<String, dynamic>.from((perfis['domingo'] as Map?) ?? _padrao)
          ..['feriado'] = Map<String, dynamic>.from((perfis['feriado'] as Map?) ?? _padrao);
      }
      if (mounted) setState(() => _dados = r);
    } catch (e) {
      if (mounted && !silencioso) setState(() => _erro = 'Não deu pra carregar. Puxe pra tentar de novo.');
    } finally {
      if (mounted && !silencioso) setState(() => _carregando = false);
    }
  }

  Future<void> _salvar() async {
    setState(() => _salvando = true);
    try {
      await supabase.rpc('salvar_modo_domingo_feriado', params: {'p_perfis': _perfis});
      if (!mounted) return;
      setState(() => _alterado = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Salvo. Vale a partir do próximo domingo ou feriado.')),
      );
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _salvando = false);
    }
  }

  num _n(Map<String, dynamic> p, String k) => (p[k] as num?) ?? 0;

  String _r(num v) => 'R\$ ${v.toStringAsFixed(2).replaceAll('.', ',')}';

  Widget _passo(String rotulo, String perfil, String chave, num passo, String Function(num) fmt, {num max = 200}) {
    final p = _perfis[perfil]!;
    final v = _n(p, chave);
    final podeEditar = context.read<AuthProvider>().podeVerFinancas;
    return Row(
      children: [
        Expanded(child: Text(rotulo, style: const TextStyle(fontSize: 14))),
        IconButton(
          icon: const Icon(Icons.remove_circle_outline),
          onPressed: !podeEditar || v - passo < 0 ? null : () => setState(() {
                p[chave] = v - passo;
                _alterado = true;
              }),
        ),
        SizedBox(width: 72, child: Text(fmt(v), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))),
        IconButton(
          icon: const Icon(Icons.add_circle_outline),
          onPressed: !podeEditar || v + passo > max ? null : () => setState(() {
                p[chave] = v + passo;
                _alterado = true;
              }),
        ),
      ],
    );
  }

  Widget _cartaoPerfil(String perfil, String titulo, String quando) {
    final p = _perfis[perfil]!;
    final ativo = p['ativo'] != false;
    final podeEditar = context.read<AuthProvider>().podeVerFinancas;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(titulo, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(quando, style: const TextStyle(fontSize: 12)),
              value: ativo,
              onChanged: !podeEditar
                  ? null
                  : (v) => setState(() {
                        p['ativo'] = v;
                        _alterado = true;
                      }),
            ),
            if (ativo) ...[
              _passo('Prazo de entrega', perfil, 'prazo', 5, (v) => '+${v.toInt()} min', max: 120),
              _passo('Mínimo do frete grátis', perfil, 'frete_gratis', 5, (v) => '+R\$ ${v.toInt()}'),
              _passo('Taxa até 3 km', perfil, 'taxa_ate3km', 1, (v) => '+R\$ ${v.toInt()}', max: 30),
              _passo('Taxa acima de 3 km', perfil, 'taxa_acima3km', 1, (v) => '+R\$ ${v.toInt()}', max: 30),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tabelaFaixas() {
    final faixas = ((_dados?['faixas'] as List?) ?? []).cast<Map>();
    final dom = _perfis['domingo']!;
    final hojeAtivo = ((_dados?['hoje'] as List?) ?? []).any((a) => a['status'] == 'ativo');
    if (faixas.isEmpty) return const SizedBox.shrink();
    const estilo = TextStyle(fontSize: 12);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Como fica no domingo (por faixa)', style: TextStyle(fontWeight: FontWeight.w600)),
            if (hojeAtivo)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Hoje o modo está ligado: os valores "normal" abaixo já incluem o ajuste.', style: TextStyle(fontSize: 12, color: Colors.deepOrange)),
              ),
            const SizedBox(height: 8),
            Table(
              columnWidths: const {0: FlexColumnWidth(1.3)},
              children: [
                const TableRow(children: [
                  Text('Faixa', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  Text('Taxa', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  Text('Grátis acima de', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  Text('Prazo', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ]),
                ...faixas.map((f) {
                  final perto = ((f['max_km'] as num?) ?? 99) <= 3;
                  final taxa = (f['taxa'] as num? ?? 0) + (perto ? _n(dom, 'taxa_ate3km') : _n(dom, 'taxa_acima3km'));
                  final fg = (f['frete_gratis'] as num?) == null ? null : (f['frete_gratis'] as num) + _n(dom, 'frete_gratis');
                  final pMin = (f['prazo_min'] as num? ?? 0) + _n(dom, 'prazo');
                  final pMax = (f['prazo_max'] as num? ?? 0) + _n(dom, 'prazo');
                  return TableRow(children: [
                    Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Text(f['nome'] as String, style: estilo)),
                    Text('${_r(f['taxa'] as num? ?? 0)} → ${_r(taxa)}', style: estilo),
                    Text(fg == null ? '—' : '${_r(f['frete_gratis'] as num)} → ${_r(fg)}', style: estilo),
                    Text('${pMin.toInt()}–${pMax.toInt()} min', style: estilo),
                  ]);
                }),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------- Hoje: um interruptor por ajuste + atalhos Domingo/Feriado ----------

  Future<void> _carregarPainel() async {
    try {
      final r = Map<String, dynamic>.from(await supabase.rpc('ajustes_hoje_painel') as Map);
      if (!mounted) return;
      setState(() => _painel = r);
      _ajustarAtualizacao();
    } catch (_) {
      // o restante da tela continua funcionando
    }
  }

  /// Enquanto o robô do iFood tem tarefa na fila, atualiza a cada 20 s.
  void _ajustarAtualizacao() {
    final estado = (_painel?['estado'] as Map?) ?? {};
    final aguardando = estado.values.any((e) => (e as Map)['status'] == 'aguardando');
    if (aguardando && _timer == null) {
      _timer = Timer.periodic(const Duration(seconds: 20), (_) => _carregarPainel());
    } else if (!aguardando) {
      _timer?.cancel();
      _timer = null;
    }
  }

  Map _estado(String chave) => ((_painel?['estado'] as Map?)?[chave] as Map?) ?? const {};

  Future<void> _definir(String chave, bool ligar) async {
    setState(() => _ocupado = true);
    try {
      await supabase.rpc('ajuste_hoje_definir', params: {'p_chave': chave, 'p_ligar': ligar, 'p_perfil': _perfilHoje});
      await _carregarPainel();
      await _carregar(silencioso: true);
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _aplicarPerfil(String perfil) async {
    final nome = perfil == 'domingo' ? 'Domingo' : 'Feriado';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Ligar tudo do $nome hoje?'),
        content: Text(
          'Liga agora os ajustes do $nome no site, no WhatsApp e no iFood'
          '${perfil == 'domingo' ? ' (no domingo a loja continua nas promoções do iFood)' : ''}. '
          'Tudo volta ao normal sozinho à noite. Depois dá pra desligar item por item.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ligar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _ocupado = true;
      _perfilHoje = perfil;
    });
    try {
      final r = Map<String, dynamic>.from(await supabase.rpc('ajustes_hoje_aplicar_perfil', params: {'p_perfil': perfil}) as Map);
      final falhas = ((r['itens'] as List?) ?? []).cast<Map>().where((i) => i['ok'] != true).toList();
      await _carregarPainel();
      await _carregar(silencioso: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: Duration(seconds: falhas.isEmpty ? 4 : 8),
        content: Text(falhas.isEmpty
            ? '$nome ligado. Volta ao normal sozinho à noite.'
            : '$nome ligado, menos: ${falhas.map((f) => '${_rotulos[f['chave']] ?? f['chave']} (${f['erro']})').join('; ')}'),
      ));
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _voltarTudo() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Voltar tudo ao normal agora?'),
        content: const Text('Desliga todos os ajustes de hoje no site, no WhatsApp e no iFood. No iFood o robô leva alguns minutos.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Voltar ao normal')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _ocupado = true);
    try {
      final r = Map<String, dynamic>.from(await supabase.rpc('ajustes_hoje_voltar_tudo') as Map);
      final falhas = ((r['itens'] as List?) ?? []).cast<Map>().where((i) => i['ok'] != true).toList();
      await _carregarPainel();
      await _carregar(silencioso: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: Duration(seconds: falhas.isEmpty ? 4 : 8),
        content: Text(falhas.isEmpty
            ? 'Voltando ao normal.'
            : 'Voltou, menos: ${falhas.map((f) => '${_rotulos[f['chave']] ?? f['chave']} (${f['erro']})').join('; ')}'),
      ));
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  static const _rotulos = {
    'prazo': 'prazo',
    'taxa': 'taxa',
    'frete_gratis': 'frete grátis',
    'ifood_preconfig': 'pré-configuração do iFood',
    'ifood_minimo': 'pedido mínimo do iFood',
    'ifood_promocoes': 'promoções do iFood',
  };

  /// Linha de status do robô do iFood.
  String _statusRobo(Map e) => switch (e['status']) {
        'aguardando' => ' · aguardando o robô…',
        'ok' => ' · feito ✅',
        'erro' => ' · falhou ⚠️ ${e['erro'] ?? ''} (desligue e ligue de novo pra tentar outra vez)',
        _ => '',
      };

  Widget _interruptor(String chave, String titulo, String detalhe, {bool habilitado = true, String extra = ''}) {
    final e = _estado(chave);
    final ligado = e['ligado'] == true;
    final podeEditar = context.read<AuthProvider>().podeVerFinancas;
    return SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(titulo),
      subtitle: Text('$detalhe$extra', style: const TextStyle(fontSize: 12)),
      value: ligado,
      onChanged: !podeEditar || !habilitado || _ocupado ? null : (v) => _definir(chave, v),
    );
  }

  Widget _cartaoHoje() {
    final hoje = ((_dados?['hoje'] as List?) ?? []).cast<Map>();
    final pulados = hoje.where((a) => a['status'] == 'pulado').length;
    final podeEditar = context.read<AuthProvider>().podeVerFinancas;
    final site = _perfis[_perfilHoje]!;
    final ifood = (_painel?['ifood'] as Map?) ?? const {};
    final ifoodOk = _painel?['ifood_disponivel'] == true;
    final preconfig = ifood['preconfig_$_perfilHoje'] ?? '—';
    final minimo = ifood['minimo_$_perfilHoje'];
    final promos = ((ifood['promocoes'] as List?) ?? const []).length;
    final ePromo = _estado('ifood_promocoes');
    final ePre = _estado('ifood_preconfig');
    final eMin = _estado('ifood_minimo');
    const titulo = TextStyle(fontWeight: FontWeight.w600, fontSize: 13);

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Hoje (chuva, movimento alto…)', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            const Text('Liga na hora e volta ao normal sozinho à noite.', style: TextStyle(fontSize: 12)),
            if (podeEditar) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.weekend_outlined),
                      label: const Text('Tudo do Domingo'),
                      onPressed: _ocupado ? null : () => _aplicarPerfil('domingo'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.celebration_outlined),
                      label: const Text('Tudo do Feriado'),
                      onPressed: _ocupado ? null : () => _aplicarPerfil('feriado'),
                    ),
                  ),
                ],
              ),
              if (((_painel?['estado'] as Map?) ?? {}).values.any((e) => (e as Map)['ligado'] == true)) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.undo),
                    label: const Text('Voltar tudo ao normal'),
                    onPressed: _ocupado ? null : _voltarTudo,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  const Expanded(child: Text('Valores dos interruptores:', style: TextStyle(fontSize: 12))),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(visualDensity: VisualDensity.compact),
                    segments: const [
                      ButtonSegment(value: 'domingo', label: Text('Domingo')),
                      ButtonSegment(value: 'feriado', label: Text('Feriado')),
                    ],
                    selected: {_perfilHoje},
                    onSelectionChanged: _ocupado ? null : (s) => setState(() => _perfilHoje = s.first),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            const Text('Site e WhatsApp · volta à meia-noite', style: titulo),
            _interruptor('prazo', 'Prazo de entrega', '+${_n(site, 'prazo').toInt()} min'),
            _interruptor('taxa', 'Taxa de entrega',
                '+R\$ ${_n(site, 'taxa_ate3km').toInt()} até 3 km, +R\$ ${_n(site, 'taxa_acima3km').toInt()} acima'),
            _interruptor('frete_gratis', 'Mínimo do frete grátis', '+R\$ ${_n(site, 'frete_gratis').toInt()}'),
            if (pulados > 0)
              Text('$pulados faixa(s) não voltaram porque você mudou o valor à mão hoje.',
                  style: const TextStyle(fontSize: 12, color: Colors.deepOrange)),
            const SizedBox(height: 8),
            const Text('iFood · robô do Portal, volta às 23h25', style: titulo),
            if (!ifoodOk)
              const Text('Robô do iFood desligado ou desconectado (Integração iFood › Robôs do iFood).',
                  style: TextStyle(fontSize: 12, color: Colors.deepOrange)),
            _interruptor('ifood_preconfig', 'Pré-configuração de entrega',
                ePre['ligado'] == true ? '${ePre['valor']} ativa' : 'Usa $preconfig (normal: ${ifood['preconfig_normal'] ?? 'Padrão'})',
                habilitado: ifoodOk, extra: _statusRobo(ePre)),
            _interruptor('ifood_minimo', 'Pedido mínimo',
                eMin['ligado'] == true ? 'R\$ ${eMin['valor']}' : 'R\$ ${minimo ?? '—'} (normal: R\$ ${ifood['minimo_normal'] ?? '—'})',
                habilitado: ifoodOk, extra: _statusRobo(eMin)),
            _interruptor('ifood_promocoes', 'Sair das promoções pagas pela loja',
                ePromo['ligado'] == true ? 'Saiu de ${ePromo['saiu']} de ${ePromo['total']}' : '$promos promoção(ões) de frete grátis com custo seu',
                habilitado: ifoodOk, extra: _statusRobo(ePromo)),
            const Text('O robô confere a fila a cada minuto; cada ação leva alguns minutos no Portal.',
                style: TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
      ),
    );
  }

  Widget _cartaoIfood() {
    final v = _dados?['ultima_verificacao_ifood'] as Map?;
    String verificacao = 'Ainda não houve verificação (roda aos domingos, até 1 h depois de fechar).';
    if (v != null) {
      final status = v['status'];
      verificacao = switch (status) {
        'ok' => '${v['data']}: pré-configuração DOMINGO ativa ✅ (menor prazo ${v['menor_prazo_visto']} min).',
        'nao_aplicada' => '${v['data']}: DOMINGO NÃO entrou ⚠️ (um pedido saiu com ${v['menor_prazo_visto']} min).',
        'sem_pedidos' => '${v['data']}: sem pedidos do iFood pra conferir.',
        'inconclusiva' => '${v['data']}: não deu pra confirmar (o robô não registrou a troca). Confira no Portal.',
        _ => '${v['data']}: conferindo os pedidos do dia.',
      };
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const [
            Text('iFood (configurado no Portal do Parceiro)', style: TextStyle(fontWeight: FontWeight.w600)),
            SizedBox(height: 8),
            Text('• DOMINGO — o robô liga todo domingo às 00h05: prazo 59 a 109 min, frete R\$ 4,99 a R\$ 31,99.', style: TextStyle(fontSize: 13)),
            Text('• FERIADO — ligada no dia do feriado: prazo 59 a 109 min, frete R\$ 4,99 a R\$ 34,99.', style: TextStyle(fontSize: 13)),
            Text('• Pedido mínimo: R\$ 40 no domingo e R\$ 50 no feriado (robô do Portal muda na véspera às 23h30 e volta às 23h25).', style: TextStyle(fontSize: 13)),
            Text('• Promoção de frete grátis paga pela loja: o robô sai no feriado (e nos domingos de teste até 29/11) e volta às 23h27.', style: TextStyle(fontSize: 13)),
          ],
        ).copyWithVerificacao(verificacao),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final podeEditar = context.watch<AuthProvider>().podeVerFinancas;
    return Scaffold(
      appBar: AppBar(title: const Text('Domingo e feriado')),
      body: RefreshIndicator(
        onRefresh: () => Future.wait([_carregar(), _carregarPainel()]),
        child: _carregando
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_erro != null) Padding(padding: const EdgeInsets.all(24), child: Text(_erro!, textAlign: TextAlign.center)),
                  if (_dados != null) ...[
                    const Text(
                      'No site e no WhatsApp, entra sozinho às 00:05 e volta à meia-noite. Em feriado com a loja fechada, não liga.',
                      style: TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    _cartaoHoje(),
                    _cartaoPerfil('domingo', 'Domingo', 'Todo domingo'),
                    _cartaoPerfil('feriado', 'Feriado', 'Feriado em que a loja abre (tem prioridade sobre o domingo)'),
                    if (podeEditar && _alterado)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: FilledButton(
                          onPressed: _salvando ? null : _salvar,
                          child: Text(_salvando ? 'Salvando…' : 'Salvar'),
                        ),
                      ),
                    _tabelaFaixas(),
                    _cartaoIfood(),
                  ],
                ],
              ),
      ),
    );
  }
}

extension on Column {
  /// Acrescenta a linha da última verificação no fim do cartão do iFood.
  Column copyWithVerificacao(String texto) => Column(
        crossAxisAlignment: crossAxisAlignment,
        children: [
          ...children,
          const SizedBox(height: 8),
          Text('Verificação automática: $texto', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ],
      );
}
