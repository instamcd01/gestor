import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:url_launcher/url_launcher.dart';

import '../config/supabase_config.dart';
import '../utils/copiar_imagem.dart';

/// Ensaio de Natal MANUAL (17/12): o Lucas anexa a foto do pet (e, se quiser, a da
/// pessoa), põe o nome e o telefone; o robô do PC gera os cenários (limpa em alta +
/// prévia com marca). Aqui ele escolhe quais prévias mandar, marca as que o cliente
/// quer e manda o Pix com o preço do pacote. Pagou → as escolhidas saem sozinhas,
/// em alta e sem marca. Banco: funções `ensaio_natal_manual_*`.

const _cenas = <String, (int, String)>{
  'tutor': (1, 'Com a família'),
  'cenario': (2, 'Na lareira'),
  'noel': (3, 'Papai Noel'),
  'pijama': (4, 'Pijama em família'),
  'treno': (5, 'Trenó na neve'),
  'gorro': (6, 'Foto de perfil (gorro)'),
};

double? _valor(int n) => n <= 0 ? null : n == 1 ? 9.90 : n <= 3 ? 19.90 : 34.90;
String _reais(double v) => 'R\$ ${v.toStringAsFixed(2).replaceAll('.', ',')}';

String _tel(String t) {
  final d = t.replaceAll(RegExp(r'\D'), '');
  final l = d.length > 11 ? d.substring(d.length - 11) : d;
  if (l.length == 11) return '(${l.substring(0, 2)}) ${l.substring(2, 7)}-${l.substring(7)}';
  return t;
}

String _erroLegivel(Object e) => e is PostgrestException ? e.message : e.toString();

class EnsaioManual {
  final String id, telefone, petNome, status;
  final double? valor;
  final String? erro;
  final Map<String, dynamic> resultados;
  final bool temPessoa;
  final DateTime criadoEm;

  EnsaioManual.fromMap(Map<String, dynamic> m)
      : id = m['id'],
        telefone = m['telefone'] ?? '',
        petNome = m['pet_nome'] ?? 'Pet',
        status = m['status'] ?? '',
        valor = (m['valor'] as num?)?.toDouble(),
        erro = m['erro'],
        resultados = Map<String, dynamic>.from(m['resultados'] ?? {}),
        temPessoa = m['tutor_media_id'] != null,
        criadoEm = DateTime.parse(m['convidado_em']).toLocal();

  Map<String, dynamic> get fotos => Map<String, dynamic>.from(resultados['fotos'] ?? {});
  List<String> _lista(String k) => List<String>.from(resultados[k] ?? const []);
  List<String> get pendentes => _lista('pendentes');
  List<String> get previasEnviadas => _lista('previas_enviadas');
  List<String> get escolhidas => _lista('escolhidas');
  bool get gerando => status == 'na_fila' || status == 'gerando';
  bool get emAberto => !['enviado', 'recusado', 'erro'].contains(status);
  int get prontas => fotos.values.where((f) => f is Map && f['limpa_link'] != null).length;

  /// Cenários que aparecem na tela: os pedidos ao robô + os já feitos.
  List<String> get cenas {
    final s = {...pendentes, ...fotos.keys};
    if (s.isEmpty) s.addAll(temPessoa ? _cenas.keys : ['cenario', 'noel', 'treno', 'gorro']);
    return _ordenar(s);
  }

  /// Mesma regra do banco (_ensaio_natal_manual_rotulos): só os 6 cenários → 1 a 6 fixo;
  /// com pose sob medida → 1, 2, 3… pela ordem (resultados.ordem, cenários padrão, resto alfabético).
  List<String> _ordenar(Iterable<String> s) {
    final ordem = List<String>.from(resultados['ordem'] ?? const []);
    int pos(String c) => ordem.contains(c) ? ordem.indexOf(c) : 1 << 20;
    return s.toSet().toList()
      ..sort((a, b) {
        final p = pos(a).compareTo(pos(b));
        if (p != 0) return p;
        final n = (_cenas[a]?.$1 ?? 99).compareTo(_cenas[b]?.$1 ?? 99);
        return n != 0 ? n : a.compareTo(b);
      });
  }

  List<String> ordenar(Iterable<String> s) => _ordenar(s);

  String rotulo(String c) {
    final todas = cenas;
    final sob = todas.any((x) => !_cenas.containsKey(x));
    final n = sob ? todas.indexOf(c) + 1 : _cenas[c]?.$1 ?? 0;
    final nomes = Map<String, dynamic>.from(resultados['nomes'] ?? const {});
    var nome = nomes[c] as String? ?? _cenas[c]?.$2 ?? c.replaceAll('_', ' ');
    if (nome.isNotEmpty) nome = nome[0].toUpperCase() + nome.substring(1);
    return '$n · $nome';
  }

  String get statusTexto => switch (status) {
        'na_fila' || 'gerando' => 'Gerando ($prontas/${cenas.length})',
        'revisar' => previasEnviadas.isEmpty ? 'Pronto pra escolher' : 'Prévias enviadas',
        'aguardando_pix' => 'Gerando Pix…',
        'aguardando_pagamento' => 'Pix de ${_reais(valor ?? 0)} enviado',
        'enviado' => 'Entregue',
        'recusado' => 'Cancelado',
        _ => status,
      };
}

class _Repo {
  static const _cols = 'id, telefone, pet_nome, status, valor, erro, resultados, tutor_media_id, convidado_em';

  Future<List<EnsaioManual>> listar() async {
    final desde = DateTime.now().subtract(const Duration(days: 7)).toUtc().toIso8601String();
    final rows = await supabase
        .from('ensaio_natal')
        .select(_cols)
        .eq('tipo', 'manual')
        .neq('status', 'recusado')
        .gte('convidado_em', desde)
        .order('convidado_em', ascending: false);
    return rows.map((r) => EnsaioManual.fromMap(r)).toList();
  }

  Future<EnsaioManual> buscar(String id) async =>
      EnsaioManual.fromMap(await supabase.from('ensaio_natal').select(_cols).eq('id', id).single());

  Future<String> criar(String tel, String pet, String fotoB64, String? pessoaB64, String? pedido, List<String> outrosPets) async {
    final r = await supabase.rpc('ensaio_natal_manual_criar', params: {
      'p_telefone': tel,
      'p_pet_nome': pet,
      'p_foto_b64': fotoB64,
      'p_tutor_b64': pessoaB64,
      'p_pedido_especial': pedido,
      // 17/12: cliente com 2+ pets manda uma foto de cada; o robô põe todos juntos na mesma cena.
      'p_pets_extra': outrosPets.isEmpty ? null : outrosPets,
    });
    return r['id'] as String;
  }

  Future<dynamic> rpc(String f, Map<String, dynamic> p) => supabase.rpc(f, params: p);
}

class EnsaioManualScreen extends StatefulWidget {
  const EnsaioManualScreen({super.key});

  @override
  State<EnsaioManualScreen> createState() => _EnsaioManualScreenState();
}

class _EnsaioManualScreenState extends State<EnsaioManualScreen> {
  final _repo = _Repo();
  List<EnsaioManual>? _lista;
  String? _erro;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _carregar();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_lista?.any((e) => e.gerando || e.status.startsWith('aguardando')) ?? false) _carregar();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final l = await _repo.listar();
      if (mounted) {
        setState(() {
          _lista = l;
          _erro = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _erro = _erroLegivel(e));
    }
  }

  Future<void> _abrir(String id) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => _DetalheEnsaio(id: id)));
    _carregar();
  }

  Future<void> _novo() async {
    final id = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const _NovoEnsaio()));
    await _carregar();
    if (id != null && mounted) _abrir(id);
  }

  @override
  Widget build(BuildContext context) {
    final l = _lista;
    return Scaffold(
      appBar: AppBar(title: const Text('Ensaio de Natal manual')),
      floatingActionButton:
          FloatingActionButton.extended(onPressed: _novo, icon: const Icon(Icons.add_a_photo), label: const Text('Novo ensaio')),
      body: _erro != null && l == null
          ? Center(child: Text(_erro!))
          : l == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _carregar,
                  child: l.isEmpty
                      ? ListView(children: const [
                          Padding(
                            padding: EdgeInsets.all(32),
                            child: Text(
                              'Nenhum ensaio manual nos últimos 7 dias.\n\nToque em "Novo ensaio", anexe a foto do pet e o nome: '
                              'o robô do PC gera os cenários e você escolhe o que mandar pro cliente.',
                              textAlign: TextAlign.center,
                            ),
                          )
                        ])
                      : ListView.separated(
                          padding: const EdgeInsets.only(bottom: 96),
                          itemCount: l.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final e = l[i];
                            final capa = e.fotos.values.whereType<Map>().map((f) => f['previa_link']).whereType<String>().firstOrNull;
                            return ListTile(
                              leading: SizedBox(
                                width: 48,
                                height: 64,
                                child: capa == null
                                    ? const Icon(Icons.pets)
                                    : ClipRRect(
                                        borderRadius: BorderRadius.circular(6), child: Image.network(capa, fit: BoxFit.cover)),
                              ),
                              title: Text('${e.petNome} · ${_tel(e.telefone)}'),
                              subtitle: Text(e.statusTexto),
                              trailing: e.gerando
                                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.chevron_right),
                              onTap: () => _abrir(e.id),
                            );
                          },
                        ),
                ),
    );
  }
}

// ---------------- Novo ensaio ----------------

class _NovoEnsaio extends StatefulWidget {
  const _NovoEnsaio();

  @override
  State<_NovoEnsaio> createState() => _NovoEnsaioState();
}

class _NovoEnsaioState extends State<_NovoEnsaio> {
  final _tel = TextEditingController();
  final _pet = TextEditingController();
  final _pedido = TextEditingController();
  XFile? _foto, _pessoa;
  final List<XFile?> _outros = [];
  bool _salvando = false;

  @override
  void dispose() {
    _tel.dispose();
    _pet.dispose();
    _pedido.dispose();
    super.dispose();
  }

  Future<XFile?> _escolher() =>
      ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, maxHeight: 1600, imageQuality: 88);

  Future<void> _salvar() async {
    final msg = ScaffoldMessenger.of(context);
    if (_foto == null || _pet.text.trim().isEmpty || _tel.text.replaceAll(RegExp(r'\D'), '').length < 10) {
      msg.showSnackBar(const SnackBar(content: Text('Falta a foto do pet, o nome ou o telefone (com DDD).')));
      return;
    }
    setState(() => _salvando = true);
    try {
      final foto = base64Encode(await _foto!.readAsBytes());
      final pessoa = _pessoa == null ? null : base64Encode(await _pessoa!.readAsBytes());
      final outros = <String>[for (final o in _outros.whereType<XFile>()) base64Encode(await o.readAsBytes())];
      final id = await _Repo().criar(_tel.text, _pet.text.trim(), foto, pessoa, _pedido.text.trim().isEmpty ? null : _pedido.text.trim(), outros);
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      if (mounted) setState(() => _salvando = false);
      msg.showSnackBar(SnackBar(content: Text('Não deu: ${_erroLegivel(e)}')));
    }
  }

  Widget _botaoFoto(String titulo, String dica, XFile? f, ValueChanged<XFile?> set) => Card(
        child: ListTile(
          leading: f == null
              ? const Icon(Icons.add_photo_alternate_outlined, size: 40)
              : FutureBuilder(
                  future: f.readAsBytes(),
                  builder: (_, s) => s.hasData
                      ? ClipRRect(borderRadius: BorderRadius.circular(6), child: Image.memory(s.data!, width: 48, height: 48, fit: BoxFit.cover))
                      : const SizedBox(width: 48),
                ),
          title: Text(titulo),
          subtitle: Text(f == null ? dica : 'Toque pra trocar'),
          trailing: f == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => set(null))),
          onTap: () async {
            final x = await _escolher();
            if (x != null && mounted) setState(() => set(x));
          },
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Novo ensaio')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _botaoFoto('Foto do pet *', 'De frente e bem iluminada', _foto, (x) => _foto = x),
            for (var i = 0; i < _outros.length; i++)
              _botaoFoto('Foto do ${i + 2}º pet', 'Uma foto de cada pet, de frente', _outros[i], (x) => x == null ? _outros.removeAt(i) : _outros[i] = x),
            if (_outros.length < 3)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.pets),
                  label: const Text('Tem mais de 1 pet? Adicionar outro pet'),
                  onPressed: () async {
                    final x = await _escolher();
                    if (x != null && mounted) setState(() => _outros.add(x));
                  },
                ),
              ),
            _botaoFoto('Foto da pessoa (opcional)', 'Libera "Com a família" e "Pijama em família"', _pessoa, (x) => _pessoa = x),
            const SizedBox(height: 12),
            TextField(
                controller: _pet,
                decoration: InputDecoration(
                    labelText: _outros.isEmpty ? 'Nome do pet *' : 'Nome dos pets *',
                    hintText: _outros.isEmpty ? null : 'Ex.: Mel e Thor',
                    border: const OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(
              controller: _tel,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                  labelText: 'WhatsApp do cliente (com DDD) *',
                  helperText: 'As prévias e o Pix saem pela conversa dele no WhatsApp da loja',
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pedido,
              maxLines: 2,
              decoration: const InputDecoration(
                  labelText: 'Pedido especial (opcional)',
                  hintText: 'Ex.: com a roupa da foto, corpo inteiro',
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _salvando ? null : _salvar,
              icon: _salvando
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome),
              label: Text(_pessoa == null ? 'Gerar os 4 cenários do pet' : 'Gerar os 6 cenários'),
            ),
            const SizedBox(height: 8),
            Text(
              'O robô do PC gera um por vez no Flow (alguns minutos). O PC precisa estar ligado. '
              'Você recebe uma notificação quando ficar pronto.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );
}

// ---------------- Detalhe: escolher, mandar prévias, cobrar ----------------

class _DetalheEnsaio extends StatefulWidget {
  final String id;
  const _DetalheEnsaio({required this.id});

  @override
  State<_DetalheEnsaio> createState() => _DetalheEnsaioState();
}

class _DetalheEnsaioState extends State<_DetalheEnsaio> {
  final _repo = _Repo();
  EnsaioManual? _e;
  final _sel = <String>{};
  bool _ocupado = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _carregar();
    _timer = Timer.periodic(const Duration(seconds: 8), (_) {
      final e = _e;
      if (e != null && (e.gerando || e.status.startsWith('aguardando') || e.resultados['remoldurar'] != null)) _carregar();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final e = await _repo.buscar(widget.id);
      if (!mounted) return;
      setState(() {
        _e = e;
        _sel.removeWhere((c) => e.fotos[c]?['limpa_link'] == null);
      });
    } catch (_) {}
  }

  Future<void> _acao(String funcao, Map<String, dynamic> p, String ok) async {
    setState(() => _ocupado = true);
    final msg = ScaffoldMessenger.of(context);
    try {
      await _repo.rpc(funcao, {'p_id': widget.id, ...p});
      _sel.clear();
      msg.showSnackBar(SnackBar(content: Text(ok)));
    } catch (e) {
      msg.showSnackBar(SnackBar(content: Text(_erroLegivel(e)), duration: const Duration(seconds: 6)));
    }
    await _carregar();
    if (mounted) setState(() => _ocupado = false);
  }

  List<String> get _selOrdenada => _e!.ordenar(_sel);
  String _nomes(List<String> l) => l.map(_e!.rotulo).join(', ');

  Future<bool> _confirmar(String titulo, String texto, String botao, {Widget? extra}) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(titulo),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(texto),
            if (extra != null) extra,
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(botao)),
          ],
        ),
      ) ??
      false;

  Future<void> _mandarPrevias() async {
    final l = _selOrdenada;
    var comTexto = true;
    final ok = await _confirmar(
      'Mandar ${l.length == 1 ? '1 prévia' : '${l.length} prévias'}?',
      'Vai pelo WhatsApp da loja, com marca d\'água e o número de cada uma: ${_nomes(l)}.',
      'Mandar',
      extra: StatefulBuilder(
        builder: (_, set) => CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: comTexto,
          onChanged: (v) => set(() => comTexto = v ?? true),
          title: const Text('Junto, o texto pedindo os números e os preços (1 · 3 · 6 fotos)'),
        ),
      ),
    );
    if (ok) await _acao('ensaio_natal_manual_enviar_previas', {'p_estilos': l, 'p_com_texto': comTexto}, 'Prévias na fila de envio');
  }

  /// Campo do valor (já com o preço do pacote): dá pra mudar na hora (ex.: 2 fotos por R$ 14,90).
  Widget _campoValor(TextEditingController c) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Valor (R\$)', helperText: 'Pode mudar se combinou outro preço', border: OutlineInputBorder()),
        ),
      );

  double? _lerValor(TextEditingController c) {
    final v = double.tryParse(c.text.trim().replaceAll('R\$', '').replaceAll(' ', '').replaceAll(',', '.'));
    if (v == null || v < 1) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Valor inválido')));
      return null;
    }
    return double.parse(v.toStringAsFixed(2));
  }

  Future<void> _cobrar() async {
    final l = _selOrdenada;
    final c = TextEditingController(text: _valor(l.length)!.toStringAsFixed(2).replaceAll('.', ','));
    final aviso = switch (l.length) {
      2 => '\n\nPreço do pacote: 2 fotos = R\$ 19,90 (o mesmo de 3).',
      4 || 5 => '\n\nPreço do pacote: ${l.length} fotos = R\$ 34,90 (o mesmo de 6).',
      _ => '',
    };
    final ok = await _confirmar('Cobrar ${l.length} foto${l.length > 1 ? 's' : ''}?',
        'O cliente recebe a lista (${_nomes(l)}) e o Pix. Pagou, as fotos saem sozinhas em alta e sem marca.$aviso',
        'Mandar Pix',
        extra: _campoValor(c));
    final v = ok ? _lerValor(c) : null;
    c.dispose();
    if (v != null) await _acao('ensaio_natal_manual_cobrar', {'p_estilos': l, 'p_valor': v}, 'Pix de ${_reais(v)} sendo gerado (sai em alguns segundos)');
  }

  Future<void> _entregarDireto() async {
    final e = _e!;
    final l = _sel.isNotEmpty ? _selOrdenada : e.escolhidas;
    if (l.isEmpty) return;
    final c = TextEditingController(text: (e.valor ?? _valor(l.length)!).toStringAsFixed(2).replaceAll('.', ','));
    final ok = await _confirmar('Entregar sem Pix?',
        'Use quando o cliente já pagou (Pix por fora, dinheiro). Vão em alta e sem marca: ${_nomes(l)}.', 'Entregar',
        extra: _campoValor(c));
    final v = ok ? _lerValor(c) : null;
    c.dispose();
    if (v != null) await _acao('ensaio_natal_manual_entregar', {'p_estilos': l, 'p_valor': v}, 'Fotos na fila de envio');
  }

  Future<void> _refazer() async {
    final l = _sel.isNotEmpty ? _selOrdenada : _e!.cenas.where((c) => _e!.fotos[c]?['limpa_link'] == null).toList();
    if (l.isEmpty) return;
    final ok = await _confirmar('Gerar de novo?', 'O robô refaz: ${_nomes(l)}. As atuais dessas somem.', 'Refazer');
    if (ok) await _acao('ensaio_natal_manual_refazer', {'p_estilos': l}, 'Na fila do robô');
  }

  Future<void> _cancelar() async {
    final ok = await _confirmar('Cancelar o ensaio?',
        'Some da lista e a conversa volta ao normal (IA e robô automático voltam a responder).', 'Cancelar ensaio');
    if (ok) {
      await _acao('ensaio_natal_manual_cancelar', {}, 'Ensaio cancelado');
      if (mounted) Navigator.pop(context);
    }
  }

  /// 17/12: tirar o "Feliz Natal! com amor, …" ou trocar o nome numa foto (o robô refaz a partir da foto crua).
  Future<void> _editarTexto(String cena, Map f) async {
    final nome = TextEditingController(text: (f['texto'] as String?) ?? _e!.petNome);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Texto da foto ${_e!.rotulo(cena)}'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('A foto leva "Feliz Natal! com amor, <nome>". Troque o nome ou tire o texto.'),
          const SizedBox(height: 12),
          TextField(controller: nome, decoration: const InputDecoration(labelText: 'Nome no texto', border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Voltar')),
          TextButton(onPressed: () => Navigator.pop(ctx, '__sem__'), child: const Text('Tirar o texto')),
          FilledButton(onPressed: () => Navigator.pop(ctx, nome.text.trim()), child: const Text('Trocar o nome')),
        ],
      ),
    );
    if (r == null || r.isEmpty) return;
    await _acao('ensaio_natal_manual_remoldurar',
        {'p_estilo': cena, 'p_nome': r == '__sem__' ? null : r, 'p_sem_texto': r == '__sem__'},
        'Pedido enviado: em ~1 minuto a foto aparece atualizada (prévia e alta).');
  }

  void _ver(String cena, Map f) => showDialog(
        context: context,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: InteractiveViewer(child: Image.network(f['limpa_link'] ?? f['previa_link']))),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('${_e!.rotulo(cena)} (alta, sem marca)'),
                TextButton.icon(
                  icon: const Icon(Icons.text_fields),
                  label: const Text('Tirar/trocar o texto'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _editarTexto(cena, f);
                  },
                ),
                // cliente que fala pelo WhatsApp pessoal (sem conversa no número da loja): baixa e manda à mão
                TextButton.icon(
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Baixar prévia (com marca)'),
                  onPressed: () => launchUrl(Uri.parse(f['previa_link']), mode: LaunchMode.externalApplication),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.download),
                  label: const Text('Baixar sem marca'),
                  onPressed: () => launchUrl(Uri.parse(f['limpa_link']), mode: LaunchMode.externalApplication),
                ),
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Fechar')),
              ]),
            ),
          ]),
        ),
      );

  Widget _tile(EnsaioManual e, String cena) {
    final f = e.fotos[cena] as Map?;
    final pronta = f?['limpa_link'] != null;
    final sel = _sel.contains(cena);
    final cs = Theme.of(context).colorScheme;
    final marcas = [
      if (e.previasEnviadas.contains(cena)) 'prévia enviada',
      if (e.escolhidas.contains(cena)) 'escolhida',
      if ((e.resultados['remoldurar'] as Map?)?.containsKey(cena) ?? false) 'atualizando o texto…',
      if (f?['erro_texto'] != null) 'erro no texto',
    ];
    return InkWell(
      onTap: pronta && e.emAberto && e.status != 'aguardando_pagamento' && e.status != 'aguardando_pix'
          ? () => setState(() => sel ? _sel.remove(cena) : _sel.add(cena))
          : pronta
              ? () => _ver(cena, f!)
              : null,
      onLongPress: pronta ? () => _ver(cena, f!) : null,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: sel ? cs.primary : cs.outlineVariant, width: sel ? 3 : 1),
          borderRadius: BorderRadius.circular(10),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(fit: StackFit.expand, children: [
          if (pronta)
            Image.network(f!['previa_link'], fit: BoxFit.cover)
          else
            Center(
              child: f?['erro'] != null
                  ? Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('Deu erro nesta.\nSelecione e use "Gerar de novo".',
                          textAlign: TextAlign.center, style: TextStyle(color: cs.error)),
                    )
                  : e.gerando
                      ? const CircularProgressIndicator()
                      : const Text('—'),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              color: Colors.black54,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Text(
                '${e.rotulo(cena)}${marcas.isEmpty ? '' : '\n${marcas.join(' · ')}'}',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
          if (sel) Positioned(top: 6, right: 6, child: Icon(Icons.check_circle, color: cs.primary, size: 28)),
          if (pronta)
            Positioned(
              top: 0,
              left: 0,
              child: IconButton(
                tooltip: 'Ver em alta',
                icon: const Icon(Icons.zoom_in, color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
                onPressed: () => _ver(cena, f!),
              ),
            ),
        ]),
      ),
    );
  }

  /// 17/12: baixa as selecionadas (ou todas) numa pasta e copia os arquivos; no WhatsApp, Ctrl+V cola todas juntas.
  Future<void> _copiarTodas(String campo) async {
    final e = _e!;
    final msg = ScaffoldMessenger.of(context);
    final cenas = (_sel.isNotEmpty ? _selOrdenada : e.ordenar(e.cenas)).where((c) => e.fotos[c]?[campo] != null).toList();
    if (cenas.isEmpty) return;
    msg.showSnackBar(SnackBar(content: Text('Baixando ${cenas.length} foto${cenas.length > 1 ? 's' : ''}…')));
    final sufixo = campo == 'previa_link' ? 'prévias' : 'em alta';
    final pasta = await baixarECopiarImagens('${e.petNome} - ${_tel(e.telefone)} - $sufixo',
        {for (final c in cenas) e.rotulo(c).replaceAll(' · ', ' - '): e.fotos[c]![campo] as String});
    if (!mounted) return;
    msg.hideCurrentSnackBar();
    if (pasta == null) {
      msg.showSnackBar(const SnackBar(content: Text('Não deu pra copiar aqui (só no app do Windows). Use a lupa de cada foto pra baixar.')));
      return;
    }
    msg.showSnackBar(SnackBar(
      duration: const Duration(seconds: 10),
      content: Text('${cenas.length} foto${cenas.length > 1 ? 's copiadas' : ' copiada'}! Na conversa do WhatsApp, aperte Ctrl+V.'),
      action: SnackBarAction(label: 'Abrir pasta', onPressed: () => abrirPasta(pasta)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final e = _e;
    if (e == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final n = _sel.length;
    final podeAgir = e.emAberto && !e.gerando && !e.status.startsWith('aguardando');
    final larg = MediaQuery.of(context).size.width;
    return Scaffold(
      appBar: AppBar(
        title: Text('${e.petNome} · ${_tel(e.telefone)}'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'refazer' => _refazer(),
              'entregar' => _entregarDireto(),
              'cancelar' => _cancelar(),
              _ => null,
            },
            itemBuilder: (_) => [
              if (podeAgir) const PopupMenuItem(value: 'refazer', child: Text('Gerar de novo (selecionadas ou com erro)')),
              if (e.emAberto && !e.gerando && (n > 0 || e.escolhidas.isNotEmpty))
                const PopupMenuItem(value: 'entregar', child: Text('Entregar sem Pix (pago por fora)')),
              if (e.emAberto) const PopupMenuItem(value: 'cancelar', child: Text('Cancelar ensaio')),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _carregar,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 120),
          children: [
            Card(
              child: ListTile(
                leading: e.gerando
                    ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(e.status == 'enviado' ? Icons.check_circle : Icons.info_outline),
                title: Text(e.statusTexto),
                subtitle: Text(switch (e.status) {
                  'na_fila' || 'gerando' => 'O robô do PC está gerando. As fotos aparecem aqui conforme ficam prontas.',
                  'revisar' => e.previasEnviadas.isEmpty
                      ? 'Toque nas fotos pra selecionar e mande as prévias.'
                      : 'Quando o cliente disser os números, selecione essas e toque em Cobrar.',
                  'aguardando_pix' || 'aguardando_pagamento' =>
                    'Escolhidas: ${_nomes(e.escolhidas)}. Pagou, as fotos saem sozinhas. Se pagou por fora: ⋮ → Entregar sem Pix.',
                  'enviado' => 'Entregues: ${_nomes(e.escolhidas)}${e.valor != null ? ' (${_reais(e.valor!)})' : ''}.',
                  _ => e.erro ?? '',
                }),
              ),
            ),
            if (e.cenas.any((c) => e.fotos[c]?['previa_link'] != null))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(spacing: 10, runSpacing: 8, children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.copy_all),
                    label: Text(n == 0 ? 'Copiar todas as prévias' : 'Copiar $n prévia${n > 1 ? 's' : ''}'),
                    onPressed: () => _copiarTodas('previa_link'),
                  ),
                  if (e.cenas.any((c) => e.fotos[c]?['limpa_link'] != null))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.hd_outlined),
                      label: Text(n == 0 ? 'Copiar todas em alta' : 'Copiar $n em alta'),
                      onPressed: () => _copiarTodas('limpa_link'),
                    ),
                ]),
              ),
            const SizedBox(height: 8),
            GridView.count(
              crossAxisCount: larg > 900 ? 4 : larg > 600 ? 3 : 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 3 / 4,
              children: [for (final c in e.cenas) _tile(e, c)],
            ),
            if (!e.temPessoa)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('Sem foto da pessoa: "Com a família" e "Pijama em família" ficaram de fora.',
                    style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
        ),
      ),
      bottomNavigationBar: !podeAgir
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: n == 0 || _ocupado ? null : _mandarPrevias,
                      icon: const Icon(Icons.send),
                      label: Text(n == 0 ? 'Mandar prévias' : 'Mandar $n prévia${n > 1 ? 's' : ''}'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: n == 0 || _ocupado ? null : _cobrar,
                      icon: const Icon(Icons.pix),
                      label: Text(n == 0 ? 'Cobrar' : 'Cobrar $n foto${n > 1 ? 's' : ''}'),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }
}
