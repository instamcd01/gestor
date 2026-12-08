import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../config/supabase_config.dart';
import '../providers/auth_provider.dart';

/// Conversa com o chefe de gabinete: resumo do dia, respostas do dono e o que
/// o chefe anotou. Quem responde é um robô no PC da loja, que busca as
/// mensagens a cada 5 min e passa pro Claude o que precisa ser feito
/// (gestor-conteudo-social/scripts/chefe).
class ChefeGabineteScreen extends StatefulWidget {
  const ChefeGabineteScreen({super.key});

  @override
  State<ChefeGabineteScreen> createState() => _ChefeGabineteScreenState();
}

class _ChefeGabineteScreenState extends State<ChefeGabineteScreen> {
  final _texto = TextEditingController();
  List<Map<String, dynamic>> _mensagens = []; // da mais nova pra mais antiga
  bool _carregando = true;
  bool _enviando = false;
  String? _erro;
  Timer? _atualizador;

  @override
  void initState() {
    super.initState();
    _carregar();
    _atualizador = Timer.periodic(const Duration(seconds: 30), (_) => _carregar());
  }

  @override
  void dispose() {
    _atualizador?.cancel();
    _texto.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final dados = await supabase
          .from('chefe_mensagens')
          .select('id, de, texto, processada_em, criado_em')
          .order('criado_em', ascending: false)
          .limit(60);
      if (!mounted) return;
      setState(() {
        _mensagens = List<Map<String, dynamic>>.from(dados);
        _carregando = false;
        _erro = null;
      });
    } catch (e) {
      debugPrint('Erro ao carregar a conversa do chefe: $e');
      if (!mounted) return;
      setState(() {
        _carregando = false;
        _erro = 'Não consegui carregar a conversa. Confira a internet.';
      });
    }
  }

  Future<void> _enviar() async {
    final texto = _texto.text.trim();
    if (texto.isEmpty || _enviando) return;
    setState(() => _enviando = true);
    try {
      await supabase.rpc('chefe_responder', params: {'p_texto': texto});
      if (!mounted) return;
      _texto.clear();
      await _carregar();
    } catch (e) {
      debugPrint('Erro ao responder ao chefe: $e');
      if (!mounted) return;
      // o texto continua no campo pra tentar de novo
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e is PostgrestException ? e.message : 'Não enviou. Confira a internet e tente de novo.'),
      ));
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  String _hora(Map<String, dynamic> m) {
    final d = DateTime.parse(m['criado_em'] as String).toLocal();
    String dois(int n) => n.toString().padLeft(2, '0');
    return '${dois(d.day)}/${dois(d.month)} ${dois(d.hour)}:${dois(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).colorScheme;
    final dono = context.watch<AuthProvider>().isDono;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Chefe de gabinete'),
        actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Atualizar', onPressed: _carregar)],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              children: [
                if (_erro != null)
                  Padding(padding: const EdgeInsets.all(12), child: Text(_erro!, style: TextStyle(color: cores.error))),
                Expanded(
                  child: _carregando
                      ? const Center(child: CircularProgressIndicator())
                      : _mensagens.isEmpty
                          ? const Center(child: Text('O resumo do dia aparece aqui.'))
                          : ListView.builder(
                              reverse: true,
                              padding: const EdgeInsets.all(12),
                              itemCount: _mensagens.length,
                              itemBuilder: (_, i) => _balao(_mensagens[i], cores),
                            ),
                ),
                if (dono) _campo(cores),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _balao(Map<String, dynamic> m, ColorScheme cores) {
    final meu = m['de'] == 'dono';
    final esperando = meu && m['processada_em'] == null;
    final corTexto = meu ? cores.onPrimaryContainer : cores.onSurface;
    return Align(
      alignment: meu ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        margin: EdgeInsets.only(bottom: 10, left: meu ? 40 : 0, right: meu ? 0 : 24),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        decoration: BoxDecoration(
          color: meu ? cores.primaryContainer : cores.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(m['texto'] as String, style: TextStyle(color: corTexto, height: 1.35)),
            const SizedBox(height: 4),
            Text(
              esperando ? '${_hora(m)} · esperando o chefe ler' : _hora(m),
              style: TextStyle(fontSize: 11, color: corTexto.withValues(alpha: 0.7)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _campo(ColorScheme cores) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _texto,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 2000,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Responder ao chefe',
                    hintText: 'Ex.: 1 sim, 2 já fiz, 3 amanhã',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _enviando ? null : _enviar,
                tooltip: 'Enviar',
                icon: _enviando
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Ele lê a cada 5 minutos, com o PC ligado. Resolve o que puder e passa o resto pro Claude fazer.',
            style: TextStyle(fontSize: 11, color: cores.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
