import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/cep_service.dart';
import '../services/faturamento_regime_export.dart';

/// Finanças › Nota Fiscal: liga/desliga a NFC-e, ambiente (teste/produção),
/// dados do emitente, e-mail do contador (envio automático dos XMLs todo dia 1),
/// resumo do mês pro DAS e as últimas notas.
/// Certificado A1 (.pfx) e CSC entram por botões próprios e vão pro cofre do banco
/// (o arquivo e a senha não ficam gravados); CNPJ vem do próprio certificado.
class NotaFiscalConfigScreen extends StatefulWidget {
  const NotaFiscalConfigScreen({super.key});

  @override
  State<NotaFiscalConfigScreen> createState() => _NotaFiscalConfigScreenState();
}

class _NotaFiscalConfigScreenState extends State<NotaFiscalConfigScreen> {
  final _db = Supabase.instance.client;
  final _brl = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
  final _dataHora = DateFormat('dd/MM HH:mm');
  bool _carregando = true;
  String? _erro;
  Map<String, dynamic>? _cfg;
  List<Map<String, dynamic>> _notas = [];
  List<Map<String, dynamic>> _envios = [];
  Map<String, dynamic>? _resumo;
  DateTime _mesResumo = DateTime(DateTime.now().year, DateTime.now().month);
  Map<String, dynamic>? _imposto;
  DateTime _mesImposto = DateTime(DateTime.now().year, DateTime.now().month);

  final _ctrl = <String, TextEditingController>{
    for (final k in ['razao_social', 'nome_fantasia', 'ie', 'logradouro', 'numero', 'complemento', 'bairro', 'cep', 'telefone', 'contador_email',
        'uf', 'municipio', 'cod_municipio'])
      k: TextEditingController(),
  };

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  @override
  void dispose() {
    for (final c in _ctrl.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _carregar() async {
    setState(() {
      _carregando = true;
      _erro = null;
    });
    try {
      final cfg = await _db.from('fiscal_config').select().maybeSingle();
      final notas = await _db
          .from('notas_fiscais')
          .select('id, numero, ambiente, status, motivo, valor_total, emitida_em, created_at, pedidos(numero_sequencial)')
          .order('created_at', ascending: false)
          .limit(30);
      final envios = await _db.from('fiscal_envios_contador').select().order('created_at', ascending: false).limit(6);
      if (cfg != null) {
        for (final e in _ctrl.entries) {
          e.value.text = (cfg[e.key] ?? '').toString();
        }
      }
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _notas = List<Map<String, dynamic>>.from(notas);
        _envios = List<Map<String, dynamic>>.from(envios);
        _carregando = false;
      });
      _carregarResumo();
      _carregarImposto();
    } catch (e) {
      if (mounted) {
        setState(() {
          _erro = '$e';
          _carregando = false;
        });
      }
    }
  }

  Future<void> _carregarResumo() async {
    final cfg = _cfg;
    if (cfg == null) return;
    try {
      final r = await _db.rpc('fiscal_resumo_mes', params: {
        'p_empresa': cfg['empresa_id'],
        'p_mes': DateFormat('yyyy-MM-dd').format(_mesResumo),
      });
      if (mounted) setState(() => _resumo = (r as List).isEmpty ? null : Map<String, dynamic>.from(r.first));
    } catch (_) {}
  }

  Future<void> _carregarImposto() async {
    final cfg = _cfg;
    if (cfg == null) return;
    try {
      final r = await _db.rpc('fiscal_estimativa_das', params: {
        'p_empresa': cfg['empresa_id'],
        'p_mes': DateFormat('yyyy-MM-dd').format(_mesImposto),
      });
      if (mounted) setState(() => _imposto = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      if (mounted) setState(() => _imposto = {'erro': '$e'});
    }
  }

  Future<void> _salvar(Map<String, dynamic> campos) async {
    try {
      await _db.from('fiscal_config').update({...campos, 'updated_at': DateTime.now().toUtc().toIso8601String()}).eq('empresa_id', _cfg!['empresa_id']);
      await _carregar();
      _aviso('Salvo');
    } catch (e) {
      _aviso('Não salvou: $e');
    }
  }

  Future<bool> _confirmar(String titulo, String texto) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(titulo),
          content: Text(texto),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirmar')),
          ],
        ),
      ) ??
      false;

  void _aviso(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _comecarConfiguracao() async {
    try {
      final empresa = await _db.rpc('get_empresa_id');
      await _db.from('fiscal_config').insert({'empresa_id': empresa});
      await _carregar();
    } catch (e) {
      _aviso('Não deu: $e');
    }
  }

  /// Envia o certificado A1 (.pfx + senha) pra função fiscal-certificado, que
  /// guarda no cofre e testa na Sefaz.
  Future<void> _enviarCertificado() async {
    final arq = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pfx', 'p12'], withData: true);
    final bytes = arq?.files.single.bytes;
    if (bytes == null || !mounted) return;
    final senhaCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Senha do certificado'),
        content: TextField(
          controller: senhaCtrl,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Senha que veio com o certificado'),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar')),
        ],
      ),
    );
    final senha = senhaCtrl.text;
    senhaCtrl.dispose();
    if (ok != true) return;
    _aviso('Enviando o certificado…');
    try {
      final r = await _db.functions.invoke('fiscal-certificado', body: {'pfx_base64': base64Encode(bytes), 'senha': senha});
      final d = Map<String, dynamic>.from(r.data as Map);
      if (d['ok'] != true) {
        _aviso(d['mensagem']?.toString() ?? 'Não deu certo.');
        return;
      }
      final sefaz = d['sefaz'] is Map ? d['sefaz']['xMotivo'] : null;
      _aviso('Certificado salvo (CNPJ ${d['cnpj']}). Sefaz: ${sefaz ?? '-'}');
      await _carregar();
    } catch (e) {
      final det = e is FunctionException ? e.details : null;
      _aviso(det is Map && det['mensagem'] != null ? det['mensagem'].toString() : 'Não deu: $e');
    }
  }

  Future<void> _cadastrarCsc() async {
    final amb = (_cfg!['ambiente'] as num?)?.toInt() ?? 2;
    final idCtrl = TextEditingController(text: (amb == 1 ? _cfg!['csc_id_producao'] : _cfg!['csc_id_homolog'])?.toString() ?? '');
    final cscCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('CSC da Sefaz (${amb == 1 ? 'produção' : 'teste'})'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Gerado no site da Sefaz do seu estado (área do contribuinte, NFC-e › CSC). O contador costuma ajudar.'),
          TextField(controller: idCtrl, decoration: const InputDecoration(labelText: 'ID do CSC (ex.: 1)')),
          TextField(controller: cscCtrl, decoration: const InputDecoration(labelText: 'Código CSC')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Salvar')),
        ],
      ),
    );
    final id = idCtrl.text.trim();
    final csc = cscCtrl.text.trim();
    idCtrl.dispose();
    cscCtrl.dispose();
    if (ok != true) return;
    try {
      await _db.rpc('fiscal_salvar_csc', params: {'p_ambiente': amb, 'p_id': id, 'p_csc': csc});
      await _carregar();
      _aviso('CSC salvo');
    } catch (e) {
      _aviso('Não salvou: ${e is PostgrestException ? e.message : e}');
    }
  }

  Future<void> _buscarCep() async {
    final end = await CepService.buscarPorCep(_ctrl['cep']!.text);
    if (end == null) {
      _aviso('CEP não encontrado');
      return;
    }
    setState(() {
      if (_ctrl['logradouro']!.text.trim().isEmpty) _ctrl['logradouro']!.text = end.rua;
      if (_ctrl['bairro']!.text.trim().isEmpty) _ctrl['bairro']!.text = end.bairro;
      _ctrl['municipio']!.text = end.cidade;
      _ctrl['uf']!.text = end.estado;
      _ctrl['cod_municipio']!.text = end.ibge;
    });
  }

  Widget _cardCertificado() {
    final c = _cfg!;
    final validade = DateTime.tryParse(c['certificado_validade']?.toString() ?? '')?.toLocal();
    final temCert = c['certificado_segredo'] != null;
    final dias = validade?.difference(DateTime.now()).inDays;
    final cor = dias == null ? Colors.grey : (dias < 0 ? Colors.red : (dias <= 30 ? Colors.orange : Colors.green));
    return _secao('Certificado digital (A1)', icone: Icons.verified_user_outlined, [
      if (!temCert)
        const Text('Sem certificado: sem ele a nota não sai e as notas dos fornecedores não chegam sozinhas.')
      else ...[
        Text('${c['certificado_titular'] ?? 'Certificado da loja'} · CNPJ ${c['cnpj'] ?? '-'}'),
        if (validade != null)
          Text(
            dias! < 0
                ? 'VENCIDO em ${DateFormat('dd/MM/yyyy').format(validade)} — renove e envie o novo'
                : 'Vale até ${DateFormat('dd/MM/yyyy').format(validade)} ($dias dias)${dias <= 30 ? ' — renove logo' : ''}',
            style: TextStyle(color: cor, fontWeight: dias <= 30 ? FontWeight.bold : null),
          ),
      ],
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: _enviarCertificado,
        child: Text(temCert ? 'Trocar certificado (.pfx)' : 'Enviar certificado (.pfx)'),
      ),
    ]);
  }

  Future<void> _enviarContador() async {
    try {
      final r = await _db.rpc('fiscal_contador_solicitar');
      _aviso(r == 'ok' ? 'Pedido de envio registrado — sai em até 1 minuto' : r.toString());
      await _carregar();
    } catch (e) {
      _aviso('Não deu: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Nota Fiscal (NFC-e)'), actions: [
        IconButton(onPressed: _carregar, icon: const Icon(Icons.refresh), tooltip: 'Atualizar'),
      ]),
      body: _carregando
          ? const Center(child: CircularProgressIndicator())
          : _erro != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Erro: $_erro')))
              : _cfg == null
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text('Esta loja ainda não tem configuração fiscal.'),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _comecarConfiguracao, child: const Text('Começar configuração fiscal')),
                      ]),
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: ListView(padding: const EdgeInsets.all(12), children: [
                          _cardImposto(),
                          _cardCertificado(),
                          _cardEmissao(),
                          _cardResumo(),
                          _cardContador(),
                          _cardEmitente(),
                          _cardNotas(),
                        ]),
                      ),
                    ),
    );
  }

  Widget _secao(String titulo, List<Widget> filhos, {IconData? icone}) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              if (icone != null) ...[Icon(icone, size: 20), const SizedBox(width: 8)],
              Text(titulo, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ]),
            const SizedBox(height: 8),
            ...filhos,
          ]),
        ),
      );

  Widget _cardEmissao() {
    final c = _cfg!;
    final producao = c['ambiente'] == 1;
    final cscOk = (producao ? c['csc_id_producao'] : c['csc_id_homolog']) != null;
    return _secao('Emissão', icone: Icons.receipt_long, [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Emissão de NFC-e ligada'),
        subtitle: Text(cscOk ? 'CSC configurado' : 'Falta o CSC da Sefaz — sem ele a nota não sai'),
        secondary: TextButton(onPressed: _cadastrarCsc, child: Text(cscOk ? 'Trocar CSC' : 'Cadastrar CSC')),
        value: c['ativo'] == true,
        onChanged: (v) async {
          if (v && !await _confirmar('Ligar a emissão?', 'A partir de agora o botão "Emitir nota" aparece nas vendas.')) return;
          _salvar({'ativo': v});
        },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Emitir automático'),
        subtitle: const Text('Pedido saiu pra entrega ou foi entregue (balcão) → nota sai sozinha'),
        value: c['emitir_automatico'] == true,
        onChanged: c['ativo'] == true ? (v) => _salvar({'emitir_automatico': v}) : null,
      ),
      const SizedBox(height: 4),
      SegmentedButton<int>(
        segments: const [
          ButtonSegment(value: 2, label: Text('Teste (homologação)')),
          ButtonSegment(value: 1, label: Text('Produção (vale de verdade)')),
        ],
        selected: {(c['ambiente'] as num?)?.toInt() ?? 2},
        onSelectionChanged: (s) async {
          final v = s.first;
          if (v == 1 &&
              !await _confirmar('Passar pra produção?', 'As notas passam a valer de verdade na Sefaz e entram no imposto do mês.')) {
            return;
          }
          _salvar({'ambiente': v});
        },
      ),
    ]);
  }

  /// Guia do Simples (DAS) estimada pelo faturamento das vendas + INSS do pró-labore.
  Widget _cardImposto() {
    final r = _imposto;
    final dia = DateFormat('dd/MM/yyyy');
    double n(String k) => (r?[k] as num?)?.toDouble() ?? 0;
    String pct(dynamic v) => '${NumberFormat('0.00', 'pt_BR').format((v as num?) ?? 0)}%';
    Widget linha(String l, String v, {bool negrito = false, Color? cor}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(l, style: TextStyle(fontWeight: negrito ? FontWeight.bold : null, color: cor))),
            Text(v, style: TextStyle(fontWeight: negrito ? FontWeight.bold : null, color: cor)),
          ]),
        );
    const cinza = TextStyle(fontSize: 12, color: Colors.grey);
    final andamento = r?['em_andamento'] == true;
    final declarado = r?['das_declarado'] as num?;
    final pagoEm = DateTime.tryParse('${r?['das_pago_em'] ?? ''}');
    final vencDas = DateTime.tryParse('${r?['das_vencimento'] ?? ''}');
    final vencInss = DateTime.tryParse('${r?['inss_pro_labore_vencimento'] ?? ''}');
    final falta = n('teto_faixa_proxima') - n('rbt12');
    return _secao('Imposto do mês (guia do Simples)', icone: Icons.account_balance_outlined, [
      Row(children: [
        IconButton(
          icon: const Icon(Icons.chevron_left),
          onPressed: () {
            setState(() => _mesImposto = DateTime(_mesImposto.year, _mesImposto.month - 1));
            _carregarImposto();
          },
        ),
        Text(DateFormat('MM/yyyy').format(_mesImposto)),
        IconButton(
          icon: const Icon(Icons.chevron_right),
          onPressed: () {
            setState(() => _mesImposto = DateTime(_mesImposto.year, _mesImposto.month + 1));
            _carregarImposto();
          },
        ),
        const Spacer(),
        if (andamento) Text('mês em andamento · ${r?['dias_passados']}/${r?['dias_mes']} dias', style: cinza),
      ]),
      if (r == null)
        const LinearProgressIndicator()
      else if (r['erro'] != null)
        Text('Não calculou: ${r['erro']}', style: const TextStyle(color: Colors.red))
      else ...[
        linha('Faturamento ${andamento ? 'até agora' : 'do mês'}', _brl.format(n('receita_total'))),
        linha('   com ICMS-ST (ração, petisco, sachê)', _brl.format(n('receita_st')), cor: Colors.grey),
        linha('   sem ST (inclui frete)', _brl.format(n('receita_sem_st')), cor: Colors.grey),
        const Divider(),
        linha(declarado != null ? 'DAS calculado' : (andamento ? 'DAS até agora' : 'DAS estimado'), _brl.format(n('das_estimado')),
            negrito: declarado == null),
        if (andamento && r['das_projetado_mes'] != null)
          linha('Projeção do mês inteiro (no ritmo atual)', _brl.format(n('das_projetado_mes')), negrito: true, cor: Colors.deepOrange),
        if (declarado != null)
          linha(pagoEm != null ? 'Guia do contador · paga em ${dia.format(pagoEm)}' : 'Guia do contador (a pagar)', _brl.format(declarado),
              negrito: true, cor: pagoEm != null ? Colors.green : Colors.deepOrange),
        if (vencDas != null) Text('Vence ${dia.format(vencDas)} (dia 20 ou o próximo dia útil)', style: cinza),
        const SizedBox(height: 6),
        Wrap(spacing: 12, runSpacing: 2, children: [
          for (final t in (r['tributos'] as List? ?? const []))
            Text('${t['tributo']} ${_brl.format((t['valor'] as num?) ?? 0)}', style: const TextStyle(fontSize: 12)),
        ]),
        const SizedBox(height: 4),
        Text(
          'Alíquota efetiva ${pct(r['aliquota_efetiva'])} (faixa ${r['faixa']}, últimos 12 meses ${_brl.format(n('rbt12'))}) · '
          'na prática ${pct(r['percentual_sobre_venda'])} do que você vende, porque a ração com ST não paga a parte do ICMS.',
          style: cinza,
        ),
        if (falta > 0 && falta < 60000)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Faltam ${_brl.format(falta)} nos últimos 12 meses pra passar de faixa: a alíquota sobe aos poucos.',
                style: const TextStyle(fontSize: 12, color: Colors.deepOrange)),
          ),
        if (r['inss_pro_labore'] != null || r['inss_guia'] != null) ...[
          const Divider(),
          if (r['inss_guia'] is Map)
            linha('INSS do seu pró-labore (guia do contador${(r['inss_guia'] as Map)['pago'] == true ? ', paga' : ', a pagar'})',
                _brl.format(((r['inss_guia'] as Map)['valor'] as num?) ?? 0),
                cor: (r['inss_guia'] as Map)['pago'] == true ? Colors.green : Colors.deepOrange)
          else
            linha('INSS do seu pró-labore (guia separada)', _brl.format(n('inss_pro_labore'))),
          Text(
            '11% de ${_brl.format(n('pro_labore'))}'
            '${vencInss != null ? ' · vence ${dia.format(vencInss)} (dia 20 ou o dia útil antes)' : ''}'
            ' · é a sua aposentadoria, não da empresa',
            style: cinza,
          ),
        ],
        const SizedBox(height: 4),
        const Text('Estimativa pelas vendas entregues, do jeito que o contador calcula. O valor que vale é o da guia dele: '
            'quando ele manda por e-mail, ela entra sozinha aqui e em Despesas.',
            style: cinza),
      ],
    ]);
  }

  Widget _cardResumo() {
    final r = _resumo;
    Widget linha(String l, String k) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [Expanded(child: Text(l)), Text(_brl.format((r?[k] as num?) ?? 0))]),
        );
    return _secao('Resumo do mês pro DAS (notas de produção)', icone: Icons.calculate_outlined, [
      Row(children: [
        IconButton(
          icon: const Icon(Icons.chevron_left),
          onPressed: () {
            setState(() => _mesResumo = DateTime(_mesResumo.year, _mesResumo.month - 1));
            _carregarResumo();
          },
        ),
        Text(DateFormat('MM/yyyy').format(_mesResumo)),
        IconButton(
          icon: const Icon(Icons.chevron_right),
          onPressed: () {
            setState(() => _mesResumo = DateTime(_mesResumo.year, _mesResumo.month + 1));
            _carregarResumo();
          },
        ),
        const Spacer(),
        Text('${r?['notas'] ?? 0} notas'),
      ]),
      linha('Total', 'total'),
      linha('Com ICMS-ST (fornecedor já pagou o ICMS)', 'receita_icms_st'),
      linha('Sem ST', 'receita_sem_st'),
      linha('PIS/COFINS monofásico (remédio, higiene)', 'receita_monofasica'),
      linha('PIS/COFINS normal', 'receita_nao_monofasica'),
      const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text('No PGDAS, a receita com ST e a monofásica são separadas e pagam menos imposto. O contador confere.',
            style: TextStyle(fontSize: 12, color: Colors.grey)),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: _gerandoPlanilha ? null : _planilhaRegime,
        icon: _gerandoPlanilha
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.table_chart_outlined, size: 18),
        label: Text('Planilha pro contador: ${DateFormat('MM/yyyy').format(_mesResumo)} pelas vendas (ST × normal)'),
      ),
      const Text('Calcula pelas vendas entregues, mesmo em mês sem nota. Vai com resumo, canais e item por item.',
          style: TextStyle(fontSize: 12, color: Colors.grey)),
    ]);
  }

  bool _gerandoPlanilha = false;

  Future<void> _planilhaRegime() async {
    setState(() => _gerandoPlanilha = true);
    try {
      final d = await FaturamentoRegimeExport.exportar(_cfg!['empresa_id'], _mesResumo);
      _aviso('${d['pedidos']} pedidos · total ${_brl.format(d['total'] ?? 0)} · ST ${_brl.format(d['st'] ?? 0)} · sem ST ${_brl.format(d['normal'] ?? 0)}');
    } catch (e) {
      _aviso('Não gerou a planilha: $e');
    } finally {
      if (mounted) setState(() => _gerandoPlanilha = false);
    }
  }

  Widget _cardContador() {
    final c = _cfg!;
    return _secao('Contador', icone: Icons.mark_email_read_outlined, [
      TextField(controller: _ctrl['contador_email'], decoration: const InputDecoration(labelText: 'E-mail do contador'), keyboardType: TextInputType.emailAddress),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Enviar os XMLs todo dia 1'),
        subtitle: const Text('Zip com as notas e cancelamentos do mês anterior + resumo'),
        value: c['contador_envio_auto'] == true,
        onChanged: (v) => _salvar({'contador_envio_auto': v}),
      ),
      Wrap(spacing: 8, children: [
        FilledButton.tonal(onPressed: () => _salvar({'contador_email': _ctrl['contador_email']!.text.trim()}), child: const Text('Salvar e-mail')),
        OutlinedButton.icon(onPressed: _enviarContador, icon: const Icon(Icons.send, size: 18), label: const Text('Enviar mês anterior agora')),
      ]),
      if (_envios.isNotEmpty) ...[
        const SizedBox(height: 8),
        for (final e in _envios)
          Text(
            '${(e['mes'] ?? '').toString().substring(0, 7)} · ${e['status']}'
            '${e['enviado_em'] != null ? ' em ${_dataHora.format(DateTime.parse(e['enviado_em']).toLocal())}' : ''}'
            '${e['qtd_notas'] != null ? ' · ${e['qtd_notas']} notas' : ''}'
            '${e['erro'] != null ? ' · ${e['erro']}' : ''}',
            style: const TextStyle(fontSize: 12),
          ),
      ],
    ]);
  }

  Widget _cardEmitente() {
    Widget campo(String k, String l, {int flex = 1}) => Expanded(
          flex: flex,
          child: Padding(padding: const EdgeInsets.all(4), child: TextField(controller: _ctrl[k], decoration: InputDecoration(labelText: l))),
        );
    return _secao('Dados da empresa na nota', icone: Icons.business_outlined, [
      Text('CNPJ ${_cfg!['cnpj'] ?? '— vem do certificado digital'}', style: const TextStyle(color: Colors.grey)),
      DropdownButtonFormField<int>(
        initialValue: ((_cfg!['crt'] as num?)?.toInt() ?? 1) == 4 ? 4 : 1,
        decoration: const InputDecoration(labelText: 'Regime'),
        items: const [
          DropdownMenuItem(value: 1, child: Text('Simples Nacional (ME/EPP)')),
          DropdownMenuItem(value: 4, child: Text('MEI')),
        ],
        onChanged: (v) => v == null ? null : _salvar({'crt': v}),
      ),
      Row(children: [campo('razao_social', 'Razão social', flex: 2), campo('nome_fantasia', 'Nome fantasia')]),
      Row(children: [campo('ie', 'Inscrição estadual'), campo('telefone', 'Telefone')]),
      Row(children: [campo('logradouro', 'Rua', flex: 3), campo('numero', 'Nº'), campo('complemento', 'Compl.')]),
      Row(children: [
        campo('bairro', 'Bairro', flex: 2),
        campo('cep', 'CEP'),
        IconButton(onPressed: _buscarCep, icon: const Icon(Icons.search), tooltip: 'Preencher cidade pelo CEP'),
      ]),
      Row(children: [campo('municipio', 'Cidade', flex: 2), campo('uf', 'UF'), campo('cod_municipio', 'Cód. IBGE')]),
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: () => _salvar({
          for (final k in ['razao_social', 'nome_fantasia', 'ie', 'logradouro', 'numero', 'complemento', 'bairro', 'cep', 'telefone',
              'municipio', 'cod_municipio'])
            k: _ctrl[k]!.text.trim().isEmpty ? null : _ctrl[k]!.text.trim(),
          'uf': _ctrl['uf']!.text.trim().isEmpty ? null : _ctrl['uf']!.text.trim().toUpperCase(),
        }),
        child: const Text('Salvar dados'),
      ),
    ]);
  }

  Widget _cardNotas() {
    const cores = {'autorizada': Colors.green, 'rejeitada': Colors.red, 'erro': Colors.orange, 'cancelada': Colors.grey};
    return _secao('Últimas notas', icone: Icons.list_alt, [
      if (_notas.isEmpty) const Text('Nenhuma nota ainda.', style: TextStyle(color: Colors.grey)),
      for (final n in _notas)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.circle, size: 12, color: cores[n['status']] ?? Colors.blueGrey),
          title: Text('Nº ${n['numero']}${n['ambiente'] == 2 ? ' (teste)' : ''} · pedido #${(n['pedidos'] as Map?)?['numero_sequencial'] ?? '-'}'
              ' · ${n['status']}'),
          subtitle: n['status'] == 'rejeitada' || n['status'] == 'erro' ? Text('${n['motivo'] ?? ''}', maxLines: 2) : null,
          trailing: Text(
            '${n['valor_total'] != null ? _brl.format(n['valor_total']) : ''}\n'
            '${_dataHora.format(DateTime.parse(n['emitida_em'] ?? n['created_at']).toLocal())}',
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12),
          ),
        ),
    ]);
  }
}
