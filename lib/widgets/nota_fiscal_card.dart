import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

/// Card "Nota fiscal (NFC-e)" no detalhe da venda: status da nota, emitir
/// (ou emitir de novo, se foi rejeitada), abrir a consulta na Sefaz e cancelar.
/// Some quando a loja não tem a emissão ligada (fiscal_config.ativo).
/// A emissão em si é feita pelo serviço inari-fiscal (fila no banco).
class NotaFiscalCard extends StatefulWidget {
  final String pedidoId;
  final bool pedidoCancelado;
  const NotaFiscalCard({super.key, required this.pedidoId, this.pedidoCancelado = false});

  @override
  State<NotaFiscalCard> createState() => _NotaFiscalCardState();
}

class _NotaFiscalCardState extends State<NotaFiscalCard> {
  final _db = Supabase.instance.client;
  bool _carregando = true;
  bool _ativo = false;
  int _ambiente = 2;
  Map<String, dynamic>? _nota;
  bool _ocupado = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final cfg = await _db.from('fiscal_config').select('ativo, ambiente').maybeSingle();
      final ambiente = (cfg?['ambiente'] as num?)?.toInt() ?? 2;
      // Só a nota do ambiente atual: a de teste não pode esconder o botão de emitir a de produção.
      final notas = await _db
          .from('notas_fiscais')
          .select('id, status, numero, serie, ambiente, chave, motivo, qrcode_url, emitida_em, valor_total')
          .eq('pedido_id', widget.pedidoId)
          .eq('ambiente', ambiente)
          .order('created_at', ascending: false)
          .limit(1);
      if (!mounted) return;
      setState(() {
        _ativo = cfg?['ativo'] == true;
        _ambiente = ambiente;
        _nota = notas.isEmpty ? null : Map<String, dynamic>.from(notas.first);
        _carregando = false;
      });
      // Enquanto está na fila/enviando, confere de novo a cada 5 s.
      _timer?.cancel();
      final st = _nota?['status'];
      if (st == 'fila' || st == 'enviando' || st == 'cancelar') {
        _timer = Timer(const Duration(seconds: 5), _carregar);
      }
    } catch (_) {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _emitir() async {
    setState(() => _ocupado = true);
    try {
      await _db.rpc('fiscal_nfce_enfileirar', params: {'p_pedido': widget.pedidoId});
      await _carregar();
    } catch (e) {
      _aviso('Não deu pra pedir a nota: $e');
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _cancelar() async {
    final ctrl = TextEditingController();
    final motivo = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancelar nota fiscal'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('A Sefaz exige um motivo (mínimo 15 letras). Ex.: "Pedido cancelado pelo cliente".'),
          const SizedBox(height: 12),
          TextField(controller: ctrl, maxLength: 255, autofocus: true, decoration: const InputDecoration(labelText: 'Motivo')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Voltar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Cancelar nota')),
        ],
      ),
    );
    if (motivo == null || motivo.isEmpty || _nota == null) return;
    setState(() => _ocupado = true);
    try {
      final r = await _db.rpc('fiscal_nfce_cancelar', params: {'p_nota': _nota!['id'], 'p_motivo': motivo});
      if (r != 'ok') _aviso(r.toString());
      await _carregar();
    } catch (e) {
      _aviso('Não deu pra cancelar: $e');
    } finally {
      if (mounted) setState(() => _ocupado = false);
    }
  }

  Future<void> _baixarXml() async {
    try {
      final r = await _db.from('notas_fiscais').select('xml, chave').eq('id', _nota!['id']).single();
      final xml = (r['xml'] ?? '').toString();
      if (xml.isEmpty) return _aviso('Esta nota ainda não tem XML.');
      await Share.shareXFiles([
        XFile.fromData(Uint8List.fromList(utf8.encode(xml)), name: '${r['chave']}-procNFe.xml', mimeType: 'application/xml'),
      ], text: 'XML da NFC-e ${r['chave']}');
    } catch (e) {
      _aviso('Não deu pra baixar o XML: $e');
    }
  }

  void _aviso(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  (String, Color, IconData) _rotulo(String st) => switch (st) {
        'fila' || 'enviando' => ('Enviando pra Sefaz…', Colors.blueGrey, Icons.hourglass_top),
        'autorizada' => ('Autorizada', Colors.green, Icons.verified_outlined),
        'rejeitada' => ('Rejeitada pela Sefaz', Colors.red, Icons.error_outline),
        'erro' => ('Erro no envio (tenta de novo sozinho)', Colors.orange, Icons.sync_problem),
        'cancelar' => ('Cancelando…', Colors.blueGrey, Icons.hourglass_top),
        'cancelada' => ('Cancelada', Colors.grey, Icons.block),
        _ => (st, Colors.grey, Icons.receipt_long),
      };

  @override
  Widget build(BuildContext context) {
    if (_carregando || !_ativo) return const SizedBox.shrink();
    final n = _nota;
    final st = n?['status'] as String?;
    final r = st == null ? null : _rotulo(st);
    final emitida = DateTime.tryParse(n?['emitida_em'] ?? '')?.toLocal();
    final podeCancelar = st == 'autorizada' && emitida != null && DateTime.now().difference(emitida).inHours < 24;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.receipt_long, size: 20),
            const SizedBox(width: 8),
            const Expanded(child: Text('Nota fiscal (NFC-e)', style: TextStyle(fontWeight: FontWeight.bold))),
            if (_ambiente == 2)
              const Chip(label: Text('teste', style: TextStyle(fontSize: 11)), visualDensity: VisualDensity.compact),
          ]),
          const SizedBox(height: 8),
          if (n == null)
            const Text('Sem nota emitida.', style: TextStyle(color: Colors.grey))
          else ...[
            Row(children: [
              Icon(r!.$3, size: 18, color: r.$2),
              const SizedBox(width: 6),
              Expanded(child: Text('Nº ${n['numero']} · ${r.$1}', style: TextStyle(color: r.$2, fontWeight: FontWeight.w600))),
            ]),
            if (emitida != null)
              Text('Emitida em ${DateFormat('dd/MM/yyyy HH:mm').format(emitida)}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
            if ((st == 'rejeitada' || st == 'erro' || st == 'autorizada') && (n['motivo'] ?? '').toString().isNotEmpty && st != 'autorizada')
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(n['motivo'].toString(), style: const TextStyle(fontSize: 12)),
              ),
            if (st == 'autorizada' && (n['motivo'] ?? '').toString().startsWith('Cancelamento recusado'))
              Text(n['motivo'].toString(), style: const TextStyle(fontSize: 12, color: Colors.red)),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (!widget.pedidoCancelado && (n == null || st == 'rejeitada' || st == 'cancelada'))
              FilledButton.icon(
                onPressed: _ocupado ? null : _emitir,
                icon: const Icon(Icons.send, size: 18),
                label: Text(n == null || st == 'cancelada' ? 'Emitir nota' : 'Emitir de novo'),
              ),
            if (st == 'autorizada' && (n?['qrcode_url'] ?? '').toString().isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => launchUrl(Uri.parse(n!['qrcode_url']), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Ver na Sefaz'),
              ),
            if (st == 'autorizada' || st == 'cancelada')
              OutlinedButton.icon(
                onPressed: _baixarXml,
                icon: const Icon(Icons.download, size: 18),
                label: const Text('Baixar XML'),
              ),
            if (podeCancelar)
              OutlinedButton.icon(
                onPressed: _ocupado ? null : _cancelar,
                icon: const Icon(Icons.block, size: 18),
                label: const Text('Cancelar nota'),
              ),
          ]),
        ]),
      ),
    );
  }
}
