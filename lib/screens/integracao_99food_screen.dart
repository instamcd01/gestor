import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/supabase_config.dart';
import '../models/marketplace.dart';
import 'plataforma_detalhe_screen.dart';

/// Configurações › Integrar com Plataformas › 99Food.
///
/// A loja conecta sozinha (autorização self-service da 99):
/// 1. "Conectar 99Food" → food99_conexao_iniciar devolve o link de autorização da 99 (vale 7 dias).
/// 2. O administrador da loja abre o link logado na 99 e clica "Autorizar".
/// 3. O banco recebe o aviso da 99, busca nome/endereço da loja autorizada e pede confirmação aqui.
/// 4. "Sim, é a minha" → food99_conexao_confirmar cria o cadastro; o robô ajusta o aceite de pedidos.
/// Nenhum código/segredo da 99 passa pelo app.
class Integracao99FoodScreen extends StatefulWidget {
  final Marketplace marketplace;
  const Integracao99FoodScreen({super.key, required this.marketplace});

  @override
  State<Integracao99FoodScreen> createState() => _Integracao99FoodScreenState();
}

class _Integracao99FoodScreenState extends State<Integracao99FoodScreen> {
  static const _emAndamento = {'gerando', 'aguardando', 'confirmar', 'conectando'};
  final _data = DateFormat('dd/MM HH:mm');

  Map<String, dynamic> _estado = {};
  bool _carregando = true;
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

  String get _status => (_estado['status'] ?? 'nenhuma').toString();

  void _agendar() {
    _timer?.cancel();
    if (!mounted || !_emAndamento.contains(_status)) return;
    _timer = Timer(Duration(seconds: _status == 'gerando' ? 2 : 5), _carregar);
  }

  String _msgErro(Object e) => e.toString().replaceAll(RegExp(r'^.*?message: |, code:.*$'), '');

  Future<void> _carregar() async {
    try {
      final r = await supabase.rpc('food99_conexao_estado');
      if (mounted) setState(() => _estado = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      debugPrint('food99_conexao_estado: $e');
    } finally {
      if (mounted) setState(() => _carregando = false);
      _agendar();
    }
  }

  Future<void> _chamar(String rpc, [Map<String, dynamic>? params]) async {
    setState(() => _ocupado = true);
    try {
      final r = await supabase.rpc(rpc, params: params);
      if (mounted) setState(() => _estado = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_msgErro(e))));
      }
    } finally {
      if (mounted) setState(() => _ocupado = false);
      _agendar();
    }
  }

  Future<void> _confirmarNao() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Não é a sua loja?'),
        content: const Text('A conexão é cancelada e a equipe da INARI é avisada pra conferir. '
            'Depois você pode gerar outro link e autorizar a loja certa.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Voltar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Não é a minha')),
        ],
      ),
    );
    if (ok == true) await _chamar('food99_conexao_confirmar', {'p_e_minha': false});
  }

  DateTime? _dataHora(dynamic v) => v == null ? null : DateTime.tryParse(v.toString())?.toLocal();

  String _situacaoLoja(dynamic sub) => switch (sub) {
        1 => 'Aberta na 99',
        2 => 'Pausada na 99',
        3 => 'Fechada na 99',
        4 => 'App 99Food Loja desconectado (a 99 tira a loja do ar)',
        5 => 'Fora do horário de funcionamento',
        6 => 'Bloqueada pela 99',
        7 => 'Sem entregador disponível',
        _ => 'Situação ainda não lida',
      };

  Widget _linha(String texto) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(texto),
      );

  Widget _botaoConectar({String rotulo = 'Conectar 99Food'}) => FilledButton.icon(
        onPressed: _ocupado ? null : () => _chamar('food99_conexao_iniciar'),
        icon: const Icon(Icons.link, size: 18),
        label: Text(rotulo),
      );

  Widget _conteudo() {
    final cs = Theme.of(context).colorScheme;
    final aviso = TextStyle(fontSize: 12, color: cs.onSurfaceVariant);
    final erro = (_estado['erro'] ?? _estado['link_erro'])?.toString();

    switch (_status) {
      case 'gerando':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Text('Pedindo o link de autorização à 99…'),
          ]),
          if (erro != null && erro.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('A 99 não respondeu: $erro', style: TextStyle(color: cs.error)),
            const SizedBox(height: 8),
            _botaoConectar(rotulo: 'Tentar de novo'),
          ],
        ]);

      case 'aguardando':
        final link = (_estado['link'] ?? '').toString();
        final expira = _dataHora(_estado['expira_em']);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Falta autorizar na 99', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          const SizedBox(height: 12),
          _linha('1. Toque em "Abrir link" (ou copie e abra no navegador do computador).'),
          _linha('2. Entre com o login de administrador da sua loja na 99 (o mesmo do painel da loja).'),
          _linha('3. Escolha a sua loja na lista e toque em "Autorizar".'),
          _linha('4. Volte aqui: em até 2 minutos aparece o nome da loja pra você confirmar.'),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: link.isEmpty ? null : () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Abrir link'),
            ),
            OutlinedButton.icon(
              onPressed: link.isEmpty
                  ? null
                  : () async {
                      await Clipboard.setData(ClipboardData(text: link));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copiado.')));
                      }
                    },
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('Copiar link'),
            ),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Expanded(child: Text('Esperando a 99 avisar que você autorizou…', style: aviso)),
          ]),
          if (expira != null) ...[
            const SizedBox(height: 6),
            Text('O pedido de conexão vale até ${_data.format(expira)}.', style: aviso),
          ],
        ]);

      case 'confirmar':
        final nome = (_estado['loja_nome'] ?? 'Loja sem nome').toString();
        final endereco = (_estado['loja_endereco'] ?? '').toString();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('A 99 autorizou esta loja. É a sua?', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(nome, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (endereco.isNotEmpty) ...[const SizedBox(height: 4), Text(endereco)],
            ]),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: _ocupado ? null : () => _chamar('food99_conexao_confirmar', {'p_e_minha': true}),
              icon: const Icon(Icons.check, size: 18),
              label: const Text('Sim, é a minha'),
            ),
            OutlinedButton(onPressed: _ocupado ? null : _confirmarNao, child: const Text('Não é a minha')),
          ]),
        ]);

      case 'conectando':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Expanded(child: Text('Conectando: ajustando a 99 pra aceitar os pedidos pela INARI…')),
          ]),
          if (erro != null && erro.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Ainda não deu: $erro (tento de novo sozinho em alguns minutos)', style: TextStyle(color: cs.error, fontSize: 12)),
          ],
        ]);

      case 'conectada':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.check_circle, color: cs.primary),
            const SizedBox(width: 8),
            const Text('99Food conectada', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          ]),
          const SizedBox(height: 8),
          if ((_estado['loja_nome'] ?? '').toString().isNotEmpty) Text(_estado['loja_nome'].toString()),
          Text(_situacaoLoja(_estado['sub_biz_status']), style: aviso),
          const SizedBox(height: 4),
          Text('Os pedidos da 99 entram na fila da INARI e são aceitos por aqui.', style: aviso),
        ]);

      default: // nenhuma, expirada, recusada, desvinculada
        final motivo = switch (_status) {
          'expirada' => 'O pedido de conexão anterior venceu sem autorização. Gere outro.',
          'recusada' => 'Você disse que a loja autorizada não era a sua; a equipe da INARI vai conferir. '
              'Pode gerar outro link e autorizar a loja certa.',
          'desvinculada' => 'A loja foi desvinculada da INARI no painel da 99. Pra voltar, conecte de novo.',
          _ => null,
        };
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Receba os pedidos da 99 na INARI', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          const SizedBox(height: 8),
          const Text('Você vai precisar do login de administrador da sua loja na 99. '
              'Leva uns 2 minutos e não precisa digitar código nenhum.'),
          if (motivo != null) ...[
            const SizedBox(height: 8),
            Text(motivo, style: TextStyle(color: cs.error)),
          ],
          const SizedBox(height: 16),
          _botaoConectar(),
        ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('99Food')),
      body: _carregando
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _carregar,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(padding: const EdgeInsets.all(16), child: _conteudo()),
                  ),
                  if (_status == 'conectada') ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => PlataformaDetalheScreen(marketplace: widget.marketplace)),
                      ).then((_) => _carregar()),
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('Configurações da 99 (entrega, zonas, observações)'),
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}
