import 'dart:async';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../config/supabase_config.dart';
import '../models/notificacao.dart';
import '../providers/auth_provider.dart';
import '../providers/notificacao_provider.dart';
import '../services/navegacao_notificacao.dart' show navigatorKey;

/// Abre/fecha o painel do chefe de gabinete de qualquer lugar (notificação,
/// push, botão da tela de notificações).
final chefeAberto = ValueNotifier<bool>(false);

void abrirChefe() => chefeAberto.value = true;

bool _ehDoChefe(Notificacao n) =>
    n.tipo == TipoNotificacao.chefeResumo || n.tipo == TipoNotificacao.chefeResposta;

/// Botão flutuante do chefe de gabinete, no canto inferior direito, por cima
/// de todas as telas do Gestor (fica no `builder` do MaterialApp). Toque abre
/// a conversa num painel sem sair da tela atual; arrastar pra cima/baixo muda
/// a altura do botão, pra não tampar outro botão da tela.
///
/// Aparece só pra dono/gerente logado em loja que tem o chefe
/// (`NotificacaoProvider.temChefe`).
class ChefeFlutuante extends StatefulWidget {
  const ChefeFlutuante({super.key, required this.child});
  final Widget child;

  @override
  State<ChefeFlutuante> createState() => _ChefeFlutuanteState();
}

class _ChefeFlutuanteState extends State<ChefeFlutuante> {
  // Distância do botão até o pé da tela. 88 = acima do botão "+" padrão das
  // telas (16 de margem + 56 de altura + folga).
  double _base = 88;
  OverlayEntry? _entrada;
  bool _telaAberta = false; // celular: conversa aberta como tela cheia

  @override
  void initState() {
    super.initState();
    chefeAberto.addListener(_mudouAberto);
  }

  @override
  void dispose() {
    chefeAberto.removeListener(_mudouAberto);
    super.dispose();
  }

  void _mudouAberto() {
    if (!mounted) return;
    // Celular: a conversa abre como tela cheia normal, assim o "voltar" do
    // Android fecha ela (o painel fica fora do Navigator e não pegaria o voltar).
    if (chefeAberto.value && MediaQuery.sizeOf(context).width < 600) {
      chefeAberto.value = false;
      _marcarAvisosLidos();
      final navegador = navigatorKey.currentState;
      if (navegador == null || _telaAberta) return;
      setState(() => _telaAberta = true);
      navegador
          .push(MaterialPageRoute(
            builder: (rota) => Scaffold(body: _PainelChefe(aoFechar: () => Navigator.of(rota).pop())),
          ))
          .whenComplete(() {
        if (mounted) setState(() => _telaAberta = false);
      });
      return;
    }
    setState(() {
      // O painel tem campo de texto, que precisa de um Overlay acima dele
      // (seleção, cursor). Este widget fica fora do Navigator, então o
      // painel ganha um Overlay próprio, com uma entrada nova a cada abertura.
      _entrada = chefeAberto.value ? OverlayEntry(builder: (_) => _PainelChefe(aoFechar: () => chefeAberto.value = false)) : null;
    });
    if (chefeAberto.value) _marcarAvisosLidos();
  }

  /// Quem abriu a conversa já viu o resumo: tira o aviso do sino.
  void _marcarAvisosLidos() {
    final provider = context.read<NotificacaoProvider>();
    for (final n in provider.notificacoes.where((n) => !n.lida && _ehDoChefe(n)).toList()) {
      provider.marcarComoLida(n.id).catchError((e) => debugPrint('Erro ao marcar aviso do chefe: $e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final temChefe = context.select<NotificacaoProvider, bool>((p) => p.temChefe);
    final pode = auth.usuarioAtual != null && (auth.isDono || auth.isGerente) && temChefe;
    if (!pode) {
      if (chefeAberto.value) WidgetsBinding.instance.addPostFrameCallback((_) => chefeAberto.value = false);
      return widget.child;
    }

    final midia = MediaQuery.of(context);
    final largo = midia.size.width >= 600;
    final tecladoAberto = midia.viewInsets.bottom > 0;
    final aberto = _entrada != null;
    final naoLidas = context.select<NotificacaoProvider, int>((p) => p.notificacoes.where((n) => !n.lida && _ehDoChefe(n)).length);
    final alturaMax = midia.size.height - midia.padding.top - 72;
    final base = _base.clamp(16.0, alturaMax < 16 ? 16.0 : alturaMax);

    return Stack(
      children: [
        widget.child,
        if (aberto)
          Positioned(
            right: 16,
            bottom: 16,
            width: (midia.size.width - 32).clamp(280.0, 420.0),
            height: (midia.size.height - 32).clamp(300.0, 640.0),
            child: _moldura(context),
          ),
        if (!aberto && !_telaAberta && !(tecladoAberto && !largo))
          Positioned(
            right: 16,
            bottom: base + midia.padding.bottom,
            child: GestureDetector(
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragUpdate: (d) => setState(() => _base = (base - d.delta.dy)),
              // Sem Tooltip: aqui fora do Navigator não há Overlay pra ele.
              child: Semantics(
                label: 'Chefe de gabinete',
                button: true,
                child: Badge.count(
                  count: naoLidas,
                  isLabelVisible: naoLidas > 0,
                  child: FloatingActionButton(
                    heroTag: null,
                    onPressed: abrirChefe,
                    child: const Icon(Icons.support_agent),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _moldura(BuildContext context) => Material(
        elevation: 12,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Overlay(initialEntries: [_entrada!], key: ObjectKey(_entrada)),
      );
}

/// Conversa com o chefe de gabinete: resumo do dia, respostas do dono e o que
/// o chefe anotou. Quem responde é um robô no PC da loja, que busca as
/// mensagens a cada 5 min e passa pro Claude o que precisa ser feito
/// (gestor-conteudo-social/scripts/chefe).
class _PainelChefe extends StatefulWidget {
  const _PainelChefe({required this.aoFechar});
  final VoidCallback aoFechar;

  @override
  State<_PainelChefe> createState() => _PainelChefeState();
}

class _PainelChefeState extends State<_PainelChefe> {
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
    setState(() {
      _enviando = true;
      _erro = null;
    });
    try {
      await supabase.rpc('chefe_responder', params: {'p_texto': texto});
      if (!mounted) return;
      _texto.clear();
      await _carregar();
    } catch (e) {
      debugPrint('Erro ao responder ao chefe: $e');
      if (!mounted) return;
      // o texto continua no campo pra tentar de novo
      setState(() => _erro = e is PostgrestException ? e.message : 'Não enviou. Confira a internet e tente de novo.');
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
    return SafeArea(
      child: Column(
        children: [
          _cabecalho(cores),
          const Divider(height: 1),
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
    );
  }

  Widget _cabecalho(ColorScheme cores) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        child: Row(
          children: [
            Icon(Icons.support_agent, color: cores.primary),
            const SizedBox(width: 10),
            const Expanded(
              child: Text('Chefe de gabinete', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            IconButton(icon: const Icon(Icons.refresh), tooltip: 'Atualizar', onPressed: _carregar),
            IconButton(icon: const Icon(Icons.close), tooltip: 'Fechar', onPressed: widget.aoFechar),
          ],
        ),
      );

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
