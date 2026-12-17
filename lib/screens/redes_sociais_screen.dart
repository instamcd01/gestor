import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/post_social.dart';
import '../providers/auth_provider.dart';
import '../repositories/datas_especiais_repository.dart';
import '../repositories/social_repository.dart';
import '../widgets/aviso_banner.dart';
import '../widgets/estado_erro_lista.dart';
import '../widgets/imagens_post_social.dart';
import 'completar_semana_screen.dart';
import 'ensaio_manual_screen.dart';
import 'post_social_detalhe.dart';
import 'post_social_novo_screen.dart';

const _semana = ['', 'seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'];
String _dd(int n) => n.toString().padLeft(2, '0');
String diaCurto(DateTime d) => '${_semana[d.weekday]}, ${_dd(d.day)}/${_dd(d.month)}';
String horaCurta(DateTime d) => '${_dd(d.hour)}:${_dd(d.minute)}';

/// Redes Sociais: o objetivo é postar todo dia sem depender de lembrar. Mostra a
/// sequência de dias com post, o que está esperando ok e os dias vazios, com um
/// botão que preenche a semana. O Instagram é publicado sozinho (Edge Function
/// `social-publicar`); o status do WhatsApp vira aviso na hora, pra compartilhar daqui.
class RedesSociaisScreen extends StatefulWidget {
  /// Post pra abrir direto (toque na notificação).
  final String? abrirGrupo;
  const RedesSociaisScreen({super.key, this.abrirGrupo});

  @override
  State<RedesSociaisScreen> createState() => _RedesSociaisScreenState();
}

class _RedesSociaisScreenState extends State<RedesSociaisScreen> {
  final _repo = SocialRepository();
  List<PostSocial>? _posts;
  List<PostInstagram> _publicados = [];
  List<Map<String, dynamic>> _ideias = [];
  List<DataEspecial> _datas = [];
  SocialConfig? _config;
  String? _erro;

  @override
  void initState() {
    super.initState();
    _carregar().then((_) async {
      if (widget.abrirGrupo == null || !mounted) return;
      final post = await _repo.buscar(widget.abrirGrupo!).catchError((_) => null);
      if (post != null && mounted) _abrir(post);
    });
  }

  Future<void> _carregar() async {
    try {
      final (posts, reels, publicados, ideias, config, datas) = await (
        _repo.agenda(),
        _repo.reelsAgendados(),
        _repo.publicados(),
        _repo.ideias(),
        _repo.config(),
        // Sem o calendário de datas a tela continua servindo.
        DatasEspeciaisRepository().proximas(dias: 15).catchError((_) => <DataEspecial>[]),
      ).wait;
      if (!mounted) return;
      setState(() {
        _posts = [...posts, ...reels]..sort((a, b) => a.quando!.compareTo(b.quando!));
        _publicados = publicados;
        _ideias = ideias;
        _config = config;
        _datas = datas;
        _erro = null;
      });
    } catch (e) {
      debugPrint('Erro ao carregar redes sociais: $e');
      if (mounted) setState(() => _erro = 'Não deu pra carregar as redes sociais.');
    }
  }

  DateTime _horarioPadrao(DateTime dia) =>
      DateTime(dia.year, dia.month, dia.day, _config?.hora ?? 11, _config?.minuto ?? 0);

  Future<void> _abrir(PostSocial post) async {
    if (post.externo) {
      // Reels do servidor de vídeos: abre o vídeo; mudar horário ou trocar é pelo Claude.
      final video = post.midiaUrl;
      if (video != null && await launchUrl(Uri.parse(video), mode: LaunchMode.externalApplication)) return;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content:
            Text('Reels agendado pelo servidor de vídeos. Ele publica sozinho no horário; pra mudar, peça ao Claude.'),
      ));
      return;
    }
    await mostrarPostSocial(context, post);
    _carregar();
  }

  Future<void> _novo({DateTime? dia, String? ideia, String? ideiaId}) async {
    final agora = DateTime.now();
    var quando = _horarioPadrao(dia ?? agora);
    if (quando.isBefore(agora)) quando = _horarioPadrao(DateTime(agora.year, agora.month, agora.day + 1));
    final criou = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => PostSocialNovoScreen(quando: quando, textoInicial: ideia)),
    );
    if (criou == true && ideiaId != null) await _repo.excluirIdeia(ideiaId);
    _carregar();
  }

  Future<void> _completar(List<DateTime> vazios) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CompletarSemanaScreen(horarios: [for (final d in vazios) _horarioPadrao(d)])),
    );
    _carregar();
  }

  Future<void> _aprovarTodos(List<PostSocial> pendentes) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => _AprovarPostsScreen(posts: pendentes)));
    _carregar();
  }

  @override
  Widget build(BuildContext context) {
    final posts = _posts;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Redes Sociais'),
          actions: [
            // Ensaio de Natal manual (17/12, temporário: tirar depois do Natal)
            TextButton.icon(
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Ensaio manual'),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const EnsaioManualScreen())),
            ),
            if (_config != null) IconButton(icon: const Icon(Icons.tune), tooltip: 'Ajustes', onPressed: _ajustes),
          ],
          bottom: const TabBar(tabs: [Tab(text: 'Calendário'), Tab(text: 'Ideias'), Tab(text: 'Resultados')]),
        ),
        floatingActionButton: posts == null
            ? null
            : FloatingActionButton.extended(
                onPressed: () => _novo(), icon: const Icon(Icons.add), label: const Text('Novo post')),
        body: _erro != null && posts == null
            ? EstadoErroLista(mensagem: _erro!, onTentarNovamente: _carregar)
            : posts == null
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(children: [_lista(_calendario(posts)), _lista(_abaIdeias()), _lista(_resultados())]),
      ),
    );
  }

  Widget _lista(List<Widget> filhos) => RefreshIndicator(
        onRefresh: _carregar,
        child: LayoutBuilder(
          builder: (context, l) {
            final lado = l.maxWidth > 900 ? (l.maxWidth - 868) / 2 : 16.0;
            return ListView(padding: EdgeInsets.fromLTRB(lado, 16, lado, 96), children: filhos);
          },
        ),
      );

  // --- Calendário ---------------------------------------------------------------

  List<Widget> _calendario(List<PostSocial> posts) {
    final agora = DateTime.now();
    final hoje = soDia(agora);
    final pendentes = posts.where((p) => p.pendente && p.quando!.isAfter(agora)).toList();
    // Só o de dias anteriores: o de hoje em diante já aparece no próprio dia.
    final atencao = posts
        .where((p) =>
            p.quando!.isBefore(hoje) && (p.comErro || (p.esperandoStatus && agora.difference(p.quando!).inHours < 24)))
        .toList();
    final vazios = diasVazios(posts, agora);

    return [
      if (_config == null)
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: AvisoBanner(
            tipo: TipoAviso.alerta,
            texto: 'O Instagram desta loja ainda não está conectado. Fale com o suporte da INARI pra ligar a '
                'publicação automática.',
          ),
        )
      else if (!_config!.publicarAtivo)
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: AvisoBanner(
            tipo: TipoAviso.alerta,
            texto: 'A publicação automática está desligada. Nada vai sair no Instagram até você ligar em Ajustes.',
          ),
        ),
      _constancia(agora, vazios.length),
      const SizedBox(height: 12),
      if (pendentes.isNotEmpty)
        Card(
          child: ListTile(
            leading: const Icon(Icons.rate_review_outlined),
            title:
                Text(pendentes.length == 1 ? '1 post esperando seu ok' : '${pendentes.length} posts esperando seu ok'),
            subtitle: const Text('Sem o seu ok eles não vão ao ar.'),
            trailing: FilledButton(onPressed: () => _aprovarTodos(pendentes), child: const Text('Ver')),
            onTap: () => _aprovarTodos(pendentes),
          ),
        ),
      if (vazios.isNotEmpty)
        Card(
          child: ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: Text(vazios.length == 1
                ? '1 dia vazio na próxima semana'
                : '${vazios.length} dias vazios na próxima semana'),
            subtitle: const Text('O Gestor monta, você confere.'),
            trailing: FilledButton(onPressed: () => _completar(vazios), child: const Text('Completar')),
            onTap: () => _completar(vazios),
          ),
        ),
      for (final p in atencao) _itemPost(p, mostrarDia: true),
      const SizedBox(height: 12),
      for (var i = 0; i <= 16; i++) ..._dia(DateTime(agora.year, agora.month, agora.day + i), posts, i),
    ];
  }

  Widget _constancia(DateTime agora, int vazios) {
    final cores = Theme.of(context).colorScheme;
    final datas = _publicados.map((p) => p.publicadoEm).toList();
    final seguidos = diasSeguidos(datas, agora);
    final dias = datas.map(soDia).toSet();
    final ultimo = datas.isEmpty ? null : agora.difference(datas.first).inDays;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              seguidos == 0
                  ? (ultimo == null ? 'Nenhum post ainda' : 'Último post há $ultimo dias')
                  : seguidos == 1
                      ? '1 dia seguido postando'
                      : '$seguidos dias seguidos postando',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              vazios == 0
                  ? 'A próxima semana está toda preenchida.'
                  : 'Próxima semana: ${7 - vazios} de 7 dias preenchidos.',
              style: TextStyle(color: cores.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                for (var i = 13; i >= 0; i--)
                  _quadradinho(DateTime(agora.year, agora.month, agora.day - i), dias, cores),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _quadradinho(DateTime d, Set<DateTime> dias, ColorScheme cores) {
    final teve = dias.contains(d);
    return Expanded(
      child: Tooltip(
        message: '${diaCurto(d)}: ${teve ? 'teve post' : 'sem post'}',
        child: Container(
          height: 26,
          margin: const EdgeInsets.symmetric(horizontal: 1.5),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: teve ? cores.primary : cores.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6),
          ),
          child:
              Text('${d.day}', style: TextStyle(fontSize: 10, color: teve ? cores.onPrimary : cores.onSurfaceVariant)),
        ),
      ),
    );
  }

  List<Widget> _dia(DateTime dia, List<PostSocial> posts, int i) {
    final doDia = posts.where((p) => soDia(p.quando!) == dia).toList();
    final datas = _datas.where((d) => d.categoria != 'temporada' && soDia(d.inicio) == dia).map((d) => d.nome).toSet();
    final cores = Theme.of(context).colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
        child: Text.rich(
          TextSpan(children: [
            TextSpan(
              text: i == 0 ? 'Hoje' : (i == 1 ? 'Amanhã' : diaCurto(dia)),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            if (datas.isNotEmpty) TextSpan(text: '  ${datas.join(' · ')}', style: TextStyle(color: cores.primary)),
          ]),
        ),
      ),
      for (final p in doDia) _itemPost(p),
      if (doDia.isEmpty)
        OutlinedButton.icon(
          onPressed: () => _novo(dia: dia),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Dia vazio. Criar post'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44), alignment: Alignment.centerLeft),
        ),
    ];
  }

  Widget _itemPost(PostSocial p, {bool mostrarDia = false}) {
    final cores = Theme.of(context).colorScheme;
    final cor = p.comErro
        ? cores.error
        : p.pendente || p.esperandoStatus
            ? Colors.orange
            : p.jaSaiu
                ? Colors.green
                : cores.primary;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: MiniaturaPost(p),
        title: Text(p.titulo, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text.rich(TextSpan(children: [
          TextSpan(text: p.situacao, style: TextStyle(color: cor, fontWeight: FontWeight.w700)),
          TextSpan(
            text: ' · ${mostrarDia ? '${diaCurto(p.quando!)} ' : ''}${horaCurta(p.quando!)} · '
                '${p.canais.map((c) => CanalSocial.rotulo(c.canal)).join(', ')}',
          ),
        ])),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _abrir(p),
      ),
    );
  }

  // --- Ideias ---------------------------------------------------------------------

  List<Widget> _abaIdeias() => [
        Text('Anote aqui na hora em que a ideia aparecer. Depois é só tocar pra virar post.',
            style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 12),
        _CampoIdeia(onSalvar: (t) async {
          final empresaId = context.read<AuthProvider>().empresaId;
          if (empresaId == null) return;
          await _repo.criarIdeia(empresaId, t);
          await _carregar();
        }),
        const SizedBox(height: 12),
        if (_ideias.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Center(child: Text('Nenhuma ideia guardada.'))),
        for (final i in _ideias)
          Card(
            child: ListTile(
              leading: const Icon(Icons.lightbulb_outline),
              title: Text(i['titulo'] as String? ?? ''),
              onTap: () => _novo(ideia: i['titulo'] as String?, ideiaId: i['id'] as String),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: 'Apagar ideia',
                onPressed: () async {
                  await _repo.excluirIdeia(i['id'] as String);
                  _carregar();
                },
              ),
            ),
          ),
      ];

  // --- Resultados -------------------------------------------------------------------

  List<Widget> _resultados() {
    final mes = DateTime.now().subtract(const Duration(days: 30));
    final recentes = _publicados.where((p) => p.publicadoEm.isAfter(mes)).toList();
    final dias = recentes.map((p) => soDia(p.publicadoEm)).toSet().length;
    final perfil = _publicados.where((p) => p.tipo != 'story').toList();
    final melhores = [...perfil]..sort((a, b) => (b.curtidas ?? 0).compareTo(a.curtidas ?? 0));
    Widget numero(String valor, String rotulo) => Expanded(
          child: Column(children: [
            Text(valor, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            Text(rotulo, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
          ]),
        );
    return [
      if (_config?.erroSincronizacao != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: AvisoBanner(
              tipo: TipoAviso.erro,
              texto: 'O Instagram não respondeu na última leitura: ${_config!.erroSincronizacao}'),
        ),
      Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            numero('${_config?.seguidores ?? '–'}', 'seguidores'),
            numero('$dias', 'dias com post\nem 30 dias'),
            numero('${recentes.length}', 'posts em\n30 dias'),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      Text('Mais curtidos', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      for (final p in melhores.take(5)) _itemInstagram(p),
      const SizedBox(height: 16),
      Text('Últimos no perfil', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      for (final p in perfil.take(15)) _itemInstagram(p),
    ];
  }

  Widget _itemInstagram(PostInstagram p) {
    final titulo = (p.legenda ?? '').trim().split('\n').first;
    return Card(
      child: ListTile(
        title: Text(titulo.isEmpty ? p.rotuloTipo : titulo, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text('${p.rotuloTipo} · ${diaCurto(p.publicadoEm)} · ${p.curtidas ?? 0} curtidas · '
            '${p.comentarios ?? 0} comentários'),
        trailing: p.permalink == null ? null : const Icon(Icons.open_in_new, size: 18),
        onTap:
            p.permalink == null ? null : () => launchUrl(Uri.parse(p.permalink!), mode: LaunchMode.externalApplication),
      ),
    );
  }

  // --- Ajustes -----------------------------------------------------------------------

  Future<void> _ajustes() async {
    final empresaId = context.read<AuthProvider>().empresaId;
    if (empresaId == null) return;
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, atualizar) {
        final c = _config!;
        Future<void> salvar({bool? publicar, bool? lembrete, String? hora}) async {
          try {
            await _repo.salvarConfig(empresaId, publicar: publicar, lembrete: lembrete, hora: hora);
            await _carregar();
            if (ctx.mounted) atualizar(() {});
          } catch (e) {
            debugPrint('Erro ao salvar ajustes de redes sociais: $e');
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Não foi possível salvar.')));
            }
          }
        }

        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(
              title: const Text('Publicar sozinho no Instagram'),
              subtitle: const Text('Só sai o que você aprovou, no horário marcado.'),
              value: c.publicarAtivo,
              onChanged: (v) => salvar(publicar: v),
            ),
            SwitchListTile(
              title: const Text('Avisar às 18h se amanhã está sem post'),
              value: c.lembreteAtivo,
              onChanged: (v) => salvar(lembrete: v),
            ),
            ListTile(
              title: const Text('Horário padrão dos posts'),
              trailing: Text('${_dd(c.hora)}:${_dd(c.minuto)}'),
              onTap: () async {
                final h = await showTimePicker(context: ctx, initialTime: TimeOfDay(hour: c.hora, minute: c.minuto));
                if (h != null) await salvar(hora: '${_dd(h.hour)}:${_dd(h.minute)}');
              },
            ),
          ]),
        );
      }),
    );
  }
}

class MiniaturaPost extends StatelessWidget {
  final PostSocial post;
  const MiniaturaPost(this.post, {super.key});

  static const _altura = 52.0;

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: _altura * 9 / 16,
          height: _altura,
          child: post.video || post.midiaUrl == null
              ? ColoredBox(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: Icon(post.video ? Icons.play_arrow : Icons.image_outlined, size: 20),
                )
              : CachedNetworkImage(
                  imageUrl: post.midiaUrl!,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 20),
                ),
        ),
      );
}

class _CampoIdeia extends StatefulWidget {
  final Future<void> Function(String) onSalvar;
  const _CampoIdeia({required this.onSalvar});

  @override
  State<_CampoIdeia> createState() => _CampoIdeiaState();
}

class _CampoIdeiaState extends State<_CampoIdeia> {
  final _texto = TextEditingController();
  bool _salvando = false;

  @override
  void dispose() {
    _texto.dispose();
    super.dispose();
  }

  Future<void> _salvar() async {
    final t = _texto.text.trim();
    if (t.isEmpty || _salvando) return;
    setState(() => _salvando = true);
    try {
      await widget.onSalvar(t);
      _texto.clear();
    } catch (e) {
      debugPrint('Erro ao guardar ideia: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Não foi possível guardar a ideia.')));
      }
    } finally {
      if (mounted) setState(() => _salvando = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _texto,
        onSubmitted: (_) => _salvar(),
        decoration: InputDecoration(
          hintText: 'Ex.: filmar o cachorro do cliente recebendo a ração',
          border: const OutlineInputBorder(),
          suffixIcon:
              IconButton(icon: const Icon(Icons.check), tooltip: 'Guardar', onPressed: _salvando ? null : _salvar),
        ),
      );
}

/// Todas as artes pendentes lado a lado: o dono bate o olho e aprova de uma vez.
class _AprovarPostsScreen extends StatefulWidget {
  final List<PostSocial> posts;
  const _AprovarPostsScreen({required this.posts});

  @override
  State<_AprovarPostsScreen> createState() => _AprovarPostsScreenState();
}

class _AprovarPostsScreenState extends State<_AprovarPostsScreen> {
  late final Set<String> _marcados = {for (final p in widget.posts) p.grupoId};
  bool _salvando = false;

  Future<void> _aprovar() async {
    setState(() => _salvando = true);
    try {
      await SocialRepository().aprovar(_marcados);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Erro ao aprovar posts: $e');
      if (!mounted) return;
      setState(() => _salvando = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Não foi possível aprovar. Tente de novo.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cores = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Aprovar posts')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
            onPressed: _salvando || _marcados.isEmpty ? null : _aprovar,
            child: Text(_marcados.length == 1 ? 'Aprovar 1 post' : 'Aprovar ${_marcados.length} posts'),
          ),
        ),
      ),
      body: GridView.builder(
        padding: const EdgeInsets.all(12),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 230, childAspectRatio: 0.5, crossAxisSpacing: 10, mainAxisSpacing: 10),
        itemCount: widget.posts.length,
        itemBuilder: (_, i) {
          final p = widget.posts[i];
          final marcado = _marcados.contains(p.grupoId);
          return InkWell(
            onTap: () => setState(() => marcado ? _marcados.remove(p.grupoId) : _marcados.add(p.grupoId)),
            child: Column(children: [
              Expanded(
                child: Stack(fit: StackFit.expand, children: [
                  Opacity(
                    opacity: marcado ? 1 : 0.4,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: p.video || p.midiaUrl == null
                          ? ColoredBox(
                              color: cores.surfaceContainerHighest, child: const Icon(Icons.play_arrow, size: 40))
                          : ImagensPostSocial(p.imagens),
                    ),
                  ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: CircleAvatar(
                      radius: 14,
                      backgroundColor: marcado ? cores.primary : cores.surface,
                      child: Icon(marcado ? Icons.check : Icons.add,
                          size: 18, color: marcado ? cores.onPrimary : cores.onSurface),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 4),
              Text('${diaCurto(p.quando!)} às ${horaCurta(p.quando!)}', style: const TextStyle(fontSize: 12)),
            ]),
          );
        },
      ),
    );
  }
}
