import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/post_social.dart';
import '../providers/auth_provider.dart';
import '../providers/branding_provider.dart';
import '../repositories/social_repository.dart';
import '../utils/arte_social.dart';
import '../widgets/arte_social_widget.dart';
import '../widgets/estado_erro_lista.dart';
import 'redes_sociais_screen.dart' show diaCurto, horaCurta;

class _Arte {
  final SugestaoSocial sugestao;
  final DateTime quando;
  final Uint8List? foto;
  final chave = GlobalKey();
  bool usar = true;
  bool salva = false;
  _Arte(this.sugestao, this.quando, this.foto);
}

/// Monta uma arte pra cada dia vazio (mais vendidos com estoque + dicas do site).
/// O dono vê todas, desmarca as que não quer e agenda o resto num toque.
class CompletarSemanaScreen extends StatefulWidget {
  final List<DateTime> horarios;
  const CompletarSemanaScreen({super.key, required this.horarios});

  @override
  State<CompletarSemanaScreen> createState() => _CompletarSemanaScreenState();
}

class _CompletarSemanaScreenState extends State<CompletarSemanaScreen> {
  final _repo = SocialRepository();
  List<_Arte>? _artes;
  MarcaArte _marca = const MarcaArte();
  String? _site;
  String? _erro;
  bool _status = true;
  int? _salvando;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _montar());
  }

  Future<void> _montar() async {
    setState(() => _erro = null);
    try {
      final branding = context.read<BrandingProvider>();
      final empresaId = context.read<AuthProvider>().empresaId!;
      final (marca, site, sugestoes) =
          // Três a mais, de reserva pra foto que não baixar.
          await (MarcaArte.carregar(branding), _repo.site(empresaId), _repo.sugerir(widget.horarios.length + 3)).wait;
      final fotos = await Future.wait([for (final s in sugestoes) baixarImagem(s.imagemUrl, aparar: true)]);
      final artes = <_Arte>[];
      for (var i = 0; i < sugestoes.length && artes.length < widget.horarios.length; i++) {
        // Produto cuja foto não baixou fica de fora: a arte sairia sem o produto.
        if (sugestoes[i].imagemUrl != null && fotos[i] == null) continue;
        artes.add(_Arte(sugestoes[i], widget.horarios[artes.length], fotos[i]));
      }
      for (final b in [marca.logo, marca.mascote, ...fotos]) {
        if (b != null && mounted) await precacheImage(MemoryImage(b), context, onError: (_, __) {});
      }
      if (!mounted) return;
      setState(() {
        _marca = marca;
        _site = site;
        _artes = artes;
      });
    } catch (e) {
      debugPrint('Erro ao montar a semana: $e');
      if (mounted) setState(() => _erro = 'Não deu pra montar as artes.');
    }
  }

  Future<void> _agendar() async {
    final empresaId = context.read<AuthProvider>().empresaId!;
    final escolhidas = _artes!.where((a) => a.usar && !a.salva).toList();
    try {
      for (var i = 0; i < escolhidas.length; i++) {
        if (!mounted) return;
        setState(() => _salvando = i + 1);
        final a = escolhidas[i];
        final produto = a.sugestao.produtoId != null;
        final url = await _repo.subirMidia(await capturarArte(a.chave), empresaId: empresaId, video: false);
        await _repo.agendar(
          empresaId: empresaId,
          titulo: produto ? a.sugestao.texto : a.sugestao.chamada,
          quando: a.quando,
          midias: {CanalSocial.stories: url, if (_status) CanalSocial.status: url},
          formato: produto ? 'arte_produto' : 'arte_recado',
          pilar: produto ? 'venda' : 'educacao',
          produtoId: a.sugestao.produtoId,
          tema: a.sugestao.tema,
        );
        a.salva = true; // se a próxima falhar, tentar de novo não repete esta
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Erro ao agendar a semana: $e');
      if (!mounted) return;
      setState(() => _salvando = null);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Parou no meio. Toque de novo pra agendar as que faltaram.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final artes = _artes;
    final branding = context.watch<BrandingProvider>();
    final n = artes?.where((a) => a.usar && !a.salva).length ?? 0;
    return Scaffold(
      appBar: AppBar(title: const Text('Completar a semana')),
      bottomNavigationBar: artes == null || artes.isEmpty
          ? null
          : SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CheckboxListTile(
                  value: _status,
                  onChanged: _salvando != null ? null : (v) => setState(() => _status = v!),
                  title: const Text('Me avisar pra pôr no status do WhatsApp também'),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: n == 0 || _salvando != null ? null : _agendar,
                      child: Text(_salvando != null
                          ? 'Agendando $_salvando...'
                          : n == 1
                              ? 'Agendar 1 story'
                              : 'Agendar $n stories'),
                    ),
                  ),
                ),
              ]),
            ),
      body: _erro != null
          ? EstadoErroLista(mensagem: _erro!, onTentarNovamente: _montar)
          : artes == null
              ? const Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('Montando as artes...'),
                  ]),
                )
              : artes.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'Nenhum produto com foto, estoque e venda recente pra sugerir agora. Use "Novo post".',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  // Sem lista preguiçosa: a captura precisa de todas as artes desenhadas.
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Center(
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 16,
                          children: [for (final a in artes) _cartao(a, branding)],
                        ),
                      ),
                    ),
    );
  }

  Widget _cartao(_Arte a, BrandingProvider branding) {
    final travado = _salvando != null || a.salva;
    return SizedBox(
      width: 160,
      child: Column(children: [
        GestureDetector(
          onTap: travado ? null : () => setState(() => a.usar = !a.usar),
          child: Opacity(
            opacity: a.usar ? 1 : 0.35,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 160,
                height: 160 * 16 / 9,
                child: FittedBox(
                  child: RepaintBoundary(
                    key: a.chave,
                    child: ArteSocialWidget(
                      tema: temaDoDia(a.quando),
                      corMarca: branding.corPrimaria,
                      nomeLoja: branding.nomeEmpresa,
                      chamada: a.sugestao.chamada,
                      texto: a.sugestao.texto,
                      foto: a.foto,
                      mascote: _marca.mascote,
                      logo: _marca.logo,
                      site: _site,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: a.usar,
          onChanged: travado ? null : (v) => setState(() => a.usar = v!),
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(a.salva ? 'Agendado' : '${diaCurto(a.quando)} ${horaCurta(a.quando)}',
              style: const TextStyle(fontSize: 12)),
        ),
      ]),
    );
  }
}
