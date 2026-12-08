import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../models/post_social.dart';
import '../models/produto.dart';
import '../providers/auth_provider.dart';
import '../providers/branding_provider.dart';
import '../providers/produto_provider.dart';
import '../repositories/social_repository.dart';
import '../utils/arte_social.dart';
import '../widgets/arte_social_widget.dart';
import '../widgets/busca_produto_sheet.dart';
import 'cortar_imagem_screen.dart';
import 'post_social_detalhe.dart' show escolherQuando;
import 'redes_sociais_screen.dart' show diaCurto, horaCurta;

enum _Tipo { produto, recado, midia }

Uint8List _fotoParaJpg(Uint8List bytes) {
  final im = img.decodeImage(bytes);
  if (im == null) throw const FormatException('imagem não abre');
  return img.encodeJpg(im.width > 1080 ? img.copyResize(im, width: 1080) : im, quality: 92);
}

/// Novo post: arte pronta (produto ou recado) ou foto/vídeo do celular. A prévia
/// é a própria arte que vai ao ar.
class PostSocialNovoScreen extends StatefulWidget {
  final DateTime quando;
  final String? textoInicial;
  const PostSocialNovoScreen({super.key, required this.quando, this.textoInicial});

  @override
  State<PostSocialNovoScreen> createState() => _PostSocialNovoScreenState();
}

class _PostSocialNovoScreenState extends State<PostSocialNovoScreen> {
  static const _limiteVideo = 100 * 1024 * 1024;

  final _repo = SocialRepository();
  final _chamada = TextEditingController();
  late final _texto = TextEditingController(text: widget.textoInicial ?? '');
  final _legenda = TextEditingController();
  final _chaves = {FormatoArte.story: GlobalKey(), FormatoArte.feed: GlobalKey()};
  late _Tipo _tipo = widget.textoInicial == null ? _Tipo.produto : _Tipo.recado;
  late DateTime _quando = widget.quando;
  late TemaArte _tema = temaDoDia(widget.quando);
  final _canais = {CanalSocial.stories, CanalSocial.status};
  MarcaArte _marca = const MarcaArte();
  String? _site;
  Produto? _produto;
  Uint8List? _foto;
  Uint8List? _midia;
  bool _video = false;
  bool _ocupado = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _carregarMarca());
  }

  Future<void> _carregarMarca() async {
    final branding = context.read<BrandingProvider>();
    final empresaId = context.read<AuthProvider>().empresaId!;
    final (marca, site) =
        await (MarcaArte.carregar(branding), _repo.site(empresaId).catchError((_) => null)).wait;
    if (!mounted) return;
    setState(() {
      _marca = marca;
      _site = site;
    });
  }

  @override
  void dispose() {
    _chamada.dispose();
    _texto.dispose();
    _legenda.dispose();
    super.dispose();
  }

  void _avisar(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _escolherProduto() async {
    final produtos = context.read<ProdutoProvider>().produtos.where((p) => p.ativo).toList();
    final p = await showModalBottomSheet<Produto>(
      context: context,
      isScrollControlled: true,
      builder: (_) => BuscaProdutoSheet(produtos: produtos, permiteCadastrarNovo: false, mostrarPrecoVenda: true),
    );
    if (p == null || !mounted) return;
    setState(() => _ocupado = true);
    final foto = await baixarImagem(p.imagemUrlExibicao, aparar: true);
    if (!mounted) return;
    setState(() {
      _ocupado = false;
      if (foto == null) return;
      _produto = p;
      _foto = foto;
      _texto.text = SocialRepository.nomeCurto(p.nome);
      if (_chamada.text.trim().isEmpty) _chamada.text = 'Pede que a gente leva';
    });
    if (foto == null) _avisar('Esse produto está sem foto. Cadastre a foto ou escolha outro.');
  }

  Future<void> _escolherMidia({required bool video}) async {
    try {
      final arquivo = video
          ? await ImagePicker().pickVideo(source: ImageSource.gallery)
          : await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 95);
      if (arquivo == null) return;
      var bytes = await arquivo.readAsBytes();
      if (!mounted) return;
      if (video) {
        if (bytes.length > _limiteVideo) {
          _avisar('Vídeo grande demais (máximo 100 MB). Corte ou comprima antes.');
          return;
        }
      } else {
        // O feed só aceita até 4:5; story e status ocupam a tela toda.
        final recorte = await Navigator.push<Uint8List>(
          context,
          MaterialPageRoute(
            builder: (_) => CortarImagemScreen(
                imagem: bytes, aspectRatio: _canais.contains(CanalSocial.feed) ? 4 / 5 : 9 / 16),
          ),
        );
        if (recorte == null) return;
        bytes = await compute(_fotoParaJpg, recorte);
      }
      if (!mounted) return;
      setState(() {
        _midia = bytes;
        _video = video;
      });
    } catch (e) {
      debugPrint('Erro ao escolher mídia do post: $e');
      _avisar('Não consegui abrir esse arquivo.');
    }
  }

  String? get _falta {
    if (_canais.isEmpty) return 'Escolha onde postar.';
    if (_tipo == _Tipo.midia) {
      if (_midia == null) return 'Escolha a foto ou o vídeo.';
    } else {
      if (_tipo == _Tipo.produto && _foto == null) return 'Escolha o produto.';
      if (_chamada.text.trim().isEmpty) return 'Escreva a frase principal.';
      if (_texto.text.trim().isEmpty) return 'Escreva o texto.';
    }
    if (_canais.contains(CanalSocial.feed) && _legenda.text.trim().isEmpty) return 'O feed precisa de legenda.';
    if (_quando.isBefore(DateTime.now())) return 'Esse horário já passou.';
    return null;
  }

  Future<void> _agendar() async {
    final falta = _falta;
    if (falta != null) {
      _avisar(falta);
      return;
    }
    final empresaId = context.read<AuthProvider>().empresaId!;
    setState(() => _ocupado = true);
    try {
      final midias = <String, String>{};
      if (_tipo == _Tipo.midia) {
        final url = await _repo.subirMidia(_midia!, empresaId: empresaId, video: _video);
        for (final c in _canais) {
          midias[c] = url;
        }
      } else {
        for (final formato in _formatos) {
          final url =
              await _repo.subirMidia(await capturarArte(_chaves[formato]!), empresaId: empresaId, video: false);
          for (final c in _canais.where((c) => (c == CanalSocial.feed) == (formato == FormatoArte.feed))) {
            midias[c] = url;
          }
        }
      }
      final legenda = _legenda.text.trim();
      await _repo.agendar(
        empresaId: empresaId,
        titulo: switch (_tipo) {
          _Tipo.produto => _texto.text.trim(),
          _Tipo.recado => _chamada.text.trim(),
          _Tipo.midia => legenda.isEmpty ? (_video ? 'Vídeo' : 'Foto') : legenda.split('\n').first,
        },
        quando: _quando,
        midias: midias,
        formato: switch (_tipo) {
          _Tipo.produto => 'arte_produto',
          _Tipo.recado => 'arte_recado',
          _Tipo.midia => 'midia_propria',
        },
        pilar: _tipo == _Tipo.produto ? 'venda' : 'engajamento',
        midiaTipo: _tipo == _Tipo.midia && _video ? 'video' : 'imagem',
        legenda: legenda.isEmpty ? null : legenda,
        produtoId: _tipo == _Tipo.produto ? _produto?.id : null,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      debugPrint('Erro ao agendar post: $e');
      _avisar('Não foi possível agendar. Tente de novo.');
      if (mounted) setState(() => _ocupado = false);
    }
  }

  List<FormatoArte> get _formatos => [
        if (_canais.isEmpty || _canais.any((c) => c != CanalSocial.feed)) FormatoArte.story,
        if (_canais.contains(CanalSocial.feed)) FormatoArte.feed,
      ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Novo post')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
            onPressed: _ocupado ? null : _agendar,
            child: Text(_ocupado ? 'Aguarde...' : 'Agendar pra ${diaCurto(_quando)} às ${horaCurta(_quando)}'),
          ),
        ),
      ),
      // A prévia fica sempre desenhada (nada de lista preguiçosa): é dela que sai a arte.
      body: LayoutBuilder(
        builder: (context, l) => SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: l.maxWidth >= 800
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: _campos()),
                  const SizedBox(width: 24),
                  SizedBox(width: 420, child: _previa()),
                ])
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_campos(), const SizedBox(height: 20), _previa()],
                ),
        ),
      ),
    );
  }

  Widget _campos() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SegmentedButton<_Tipo>(
          segments: const [
            ButtonSegment(value: _Tipo.produto, label: Text('Produto')),
            ButtonSegment(value: _Tipo.recado, label: Text('Recado')),
            ButtonSegment(value: _Tipo.midia, label: Text('Foto/vídeo')),
          ],
          showSelectedIcon: false,
          selected: {_tipo},
          onSelectionChanged: (s) => setState(() => _tipo = s.first),
        ),
        const SizedBox(height: 16),
        const Text('Onde postar'),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          for (final c in const [CanalSocial.stories, CanalSocial.feed, CanalSocial.status])
            FilterChip(
              label: Text(CanalSocial.rotulo(c)),
              selected: _canais.contains(c),
              onSelected: (v) => setState(() {
                v ? _canais.add(c) : _canais.remove(c);
                // A foto foi recortada pro canal de antes.
                if (c == CanalSocial.feed && !_video) _midia = null;
              }),
            ),
        ]),
        if (_canais.contains(CanalSocial.status))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('O status não sai sozinho: na hora você recebe um aviso e compartilha daqui.',
                style: Theme.of(context).textTheme.bodySmall),
          ),
        const SizedBox(height: 16),
        if (_tipo == _Tipo.produto) ...[
          OutlinedButton.icon(
            onPressed: _ocupado ? null : _escolherProduto,
            icon: const Icon(Icons.search),
            label: Text(_produto == null ? 'Escolher produto' : 'Trocar produto'),
          ),
          const SizedBox(height: 12),
        ],
        if (_tipo == _Tipo.midia)
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _ocupado ? null : () => _escolherMidia(video: false),
                icon: const Icon(Icons.photo_outlined),
                label: const Text('Foto'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _ocupado ? null : () => _escolherMidia(video: true),
                icon: const Icon(Icons.videocam_outlined),
                label: const Text('Vídeo'),
              ),
            ),
          ])
        else ...[
          TextField(
            controller: _chamada,
            maxLength: 40,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Frase principal', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _texto,
            maxLength: 160,
            maxLines: null,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: _tipo == _Tipo.produto ? 'Nome do produto' : 'Recado',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            ChoiceChip(
              label: const Text('Cor da loja'),
              selected: _tema == TemaArte.marca,
              onSelected: (_) => setState(() => _tema = TemaArte.marca),
            ),
            ChoiceChip(
              label: const Text('Natal'),
              selected: _tema == TemaArte.natal,
              onSelected: (_) => setState(() => _tema = TemaArte.natal),
            ),
          ]),
        ],
        if (_canais.contains(CanalSocial.feed)) ...[
          const SizedBox(height: 16),
          TextField(
            controller: _legenda,
            maxLength: 2200,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(labelText: 'Legenda do feed', border: OutlineInputBorder()),
          ),
        ],
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.schedule),
          title: Text('${diaCurto(_quando)} às ${horaCurta(_quando)}'),
          trailing: const Text('Mudar'),
          onTap: () async {
            final q = await escolherQuando(context, _quando);
            if (q != null && mounted) setState(() => _quando = q);
          },
        ),
      ]);

  Widget _previa() {
    if (_tipo == _Tipo.midia) {
      if (_midia == null) return const SizedBox.shrink();
      return _video
          ? const Card(child: ListTile(leading: Icon(Icons.check_circle_outline), title: Text('Vídeo escolhido')))
          : SizedBox(height: 420, child: Image.memory(_midia!, fit: BoxFit.contain));
    }
    final branding = context.watch<BrandingProvider>();
    final chamada = _chamada.text.trim();
    final texto = _texto.text.trim();
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final f in _formatos)
          SizedBox(
            width: _formatos.length == 1 ? 260 : 200,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio: f.largura / f.altura,
                child: FittedBox(
                  child: RepaintBoundary(
                    key: _chaves[f],
                    child: ArteSocialWidget(
                      formato: f,
                      tema: _tema,
                      corMarca: branding.corPrimaria,
                      nomeLoja: branding.nomeEmpresa,
                      chamada: chamada.isEmpty ? 'Frase principal' : chamada,
                      texto: texto.isNotEmpty
                          ? texto
                          : _tipo == _Tipo.produto
                              ? 'Escolha o produto'
                              : 'Seu recado aqui',
                      foto: _tipo == _Tipo.produto ? _foto : null,
                      mascote: _marca.mascote,
                      logo: _marca.logo,
                      site: _site,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
