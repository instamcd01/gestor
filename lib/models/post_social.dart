/// Canal de um post (`posts_conteudo.canal`).
class CanalSocial {
  static const stories = 'stories';
  static const feed = 'feed';
  static const status = 'status';

  /// Reels do servidor de vídeos (motor da Hype): só aparece na agenda, quem publica é ele.
  static const reels = 'reels';

  static String rotulo(String canal) => switch (canal) {
        stories => 'Story',
        feed => 'Feed',
        reels => 'Reels',
        _ => 'Status do WhatsApp',
      };
}

/// Uma linha de `posts_conteudo`: o post em UM canal.
class PostCanal {
  final String id;
  final String canal;
  final String status;
  final String? midiaUrl;
  final String? erro;
  final DateTime? publicadoEm;

  const PostCanal(
      {required this.id, required this.canal, required this.status, this.midiaUrl, this.erro, this.publicadoEm});
}

/// Um post da agenda: as linhas do mesmo `grupo_id` (story, feed, status).
class PostSocial {
  final String grupoId;
  final String titulo;
  final String? legenda;
  final String midiaTipo;

  /// Carrossel do feed: as imagens depois da capa.
  final List<String> midiasExtra;
  final DateTime? quando;
  final List<PostCanal> canais;

  /// Agendado fora do Gestor (Reels do servidor de vídeos): só consulta, não edita nem aprova aqui.
  final bool externo;

  const PostSocial({
    required this.grupoId,
    required this.titulo,
    required this.canais,
    this.legenda,
    this.midiaTipo = 'imagem',
    this.midiasExtra = const [],
    this.quando,
    this.externo = false,
  });

  /// Reels vindo da função `social-reels-agenda` (`{id, titulo, quando, situacao, tipo, erro, video}`).
  factory PostSocial.doServidorDeVideos(Map<String, dynamic> r) {
    final situacao = r['situacao'] as String? ?? 'aprovado';
    final status = switch (situacao) {
      'publicado' => 'publicado',
      'erro' => 'erro',
      _ => 'aprovado',
    };
    return PostSocial(
      grupoId: 'reels:${r['id']}',
      titulo: r['titulo'] as String? ?? 'Reels',
      midiaTipo: 'video',
      quando: DateTime.parse(r['quando'] as String).toLocal(),
      externo: true,
      canais: [
        PostCanal(
            id: r['id'] as String,
            canal: CanalSocial.reels,
            status: status,
            erro: r['erro'] as String?,
            midiaUrl: r['video'] as String?)
      ],
    );
  }

  static List<PostSocial> agrupar(Iterable<Map<String, dynamic>> linhas) {
    final grupos = <String, List<Map<String, dynamic>>>{};
    for (final l in linhas) {
      grupos.putIfAbsent(l['grupo_id'] as String, () => []).add(l);
    }
    const ordem = [CanalSocial.stories, CanalSocial.feed, CanalSocial.status];
    DateTime? data(dynamic v) => v == null ? null : DateTime.parse(v as String).toLocal();
    return [
      for (final g in grupos.entries)
        PostSocial(
          grupoId: g.key,
          titulo: (g.value.first['titulo'] ?? g.value.first['tema'] ?? 'Post') as String,
          legenda: g.value.map((l) => l['copy_texto'] as String?).firstWhere((t) => t != null, orElse: () => null),
          midiaTipo: g.value.first['midia_tipo'] as String? ?? 'imagem',
          midiasExtra: [for (final l in g.value) ...?(l['midias_extra'] as List?)?.cast<String>()],
          quando: data(g.value.first['agendado_para']),
          canais: [
            for (final l in g.value)
              PostCanal(
                id: l['id'] as String,
                canal: l['canal'] as String,
                status: l['status'] as String,
                midiaUrl: l['midia_url'] as String?,
                erro: l['erro'] as String?,
                publicadoEm: data(l['publicado_em']),
              ),
          ]..sort((a, b) => ordem.indexOf(a.canal).compareTo(ordem.indexOf(b.canal))),
        ),
    ];
  }

  bool _algum(String s) => canais.any((c) => c.status == s);

  bool get video => midiaTipo == 'video';
  String? get midiaUrl => canais.map((c) => c.midiaUrl).firstWhere((u) => u != null, orElse: () => null);

  /// Todas as imagens, na ordem em que saem (a do carrossel começa pela capa do feed).
  List<String> get imagens {
    if (midiasExtra.isEmpty) return [if (midiaUrl != null) midiaUrl!];
    final capa = canais.where((c) => c.canal == CanalSocial.feed).firstOrNull?.midiaUrl;
    return [if (capa != null) capa, ...midiasExtra];
  }

  bool get pendente => _algum('pendente_aprovacao');
  bool get comErro => _algum('erro');
  bool get esperandoStatus => _algum('avisado');
  bool get noInstagram => canais.any((c) => c.canal != CanalSocial.status);
  PostCanal? get canalStatus => canais.where((c) => c.canal == CanalSocial.status).firstOrNull;

  /// Já saiu (ou está saindo) em algum canal: não dá mais pra excluir o post inteiro.
  bool get jaSaiu => _algum('publicado') || _algum('publicando');
  bool get editavel => canais.any((c) => const ['pendente_aprovacao', 'aprovado', 'erro'].contains(c.status));

  /// O dia está garantido: vai ou já foi pro Instagram.
  bool get garanteODia => canais
      .any((c) => c.canal != CanalSocial.status && const ['aprovado', 'publicando', 'publicado'].contains(c.status));

  /// Resumo do post, pelo que mais pede atenção.
  String get situacao {
    if (comErro) return 'Não saiu';
    if (pendente) return 'Esperando seu ok';
    if (_algum('publicando')) return 'Publicando';
    if (esperandoStatus) return 'Falta o status';
    if (_algum('aprovado')) return 'Agendado';
    return 'Publicado';
  }
}

/// Post que está no perfil do Instagram, por qualquer caminho.
class PostInstagram {
  final String tipo; // story | feed | reels
  final String? legenda;
  final String? permalink;
  final DateTime publicadoEm;
  final int? curtidas;
  final int? comentarios;

  const PostInstagram({
    required this.tipo,
    required this.publicadoEm,
    this.legenda,
    this.permalink,
    this.curtidas,
    this.comentarios,
  });

  factory PostInstagram.fromSupabase(Map<String, dynamic> r) => PostInstagram(
        tipo: r['tipo'] as String,
        legenda: r['legenda'] as String?,
        permalink: r['permalink'] as String?,
        publicadoEm: DateTime.parse(r['publicado_em'] as String).toLocal(),
        curtidas: (r['curtidas'] as num?)?.toInt(),
        comentarios: (r['comentarios'] as num?)?.toInt(),
      );

  String get rotuloTipo => switch (tipo) { 'story' => 'Story', 'reels' => 'Reels', _ => 'Feed' };
}

class SocialConfig {
  final bool publicarAtivo;
  final bool lembreteAtivo;
  final int hora;
  final int minuto;
  final int? seguidores;
  final String? erroSincronizacao;

  const SocialConfig({
    required this.publicarAtivo,
    required this.lembreteAtivo,
    required this.hora,
    required this.minuto,
    this.seguidores,
    this.erroSincronizacao,
  });

  factory SocialConfig.fromSupabase(Map<String, dynamic> r) {
    final h = (r['hora_padrao'] as String).split(':');
    return SocialConfig(
      publicarAtivo: r['publicar_ativo'] as bool,
      lembreteAtivo: r['lembrete_ativo'] as bool,
      hora: int.parse(h[0]),
      minuto: int.parse(h[1]),
      seguidores: (r['seguidores'] as num?)?.toInt(),
      erroSincronizacao: r['erro_sincronizacao'] as String?,
    );
  }
}

DateTime soDia(DateTime d) => DateTime(d.year, d.month, d.day);

/// Dias seguidos com post no Instagram, terminando hoje. Se hoje ainda não teve,
/// conta até ontem: a sequência só quebra quando o dia acaba.
int diasSeguidos(Iterable<DateTime> publicacoes, DateTime agora) {
  final dias = publicacoes.map(soDia).toSet();
  var d = soDia(agora);
  if (!dias.contains(d)) d = DateTime(d.year, d.month, d.day - 1);
  var n = 0;
  while (dias.contains(d)) {
    n++;
    d = DateTime(d.year, d.month, d.day - 1);
  }
  return n;
}

/// Os próximos [dias] dias (a partir de amanhã) sem post garantido nem esperando ok.
List<DateTime> diasVazios(List<PostSocial> posts, DateTime agora, {int dias = 7}) {
  final ocupados = {
    for (final p in posts)
      if (p.quando != null && (p.garanteODia || (p.pendente && p.noInstagram))) soDia(p.quando!),
  };
  return [
    for (var i = 1; i <= dias; i++) DateTime(agora.year, agora.month, agora.day + i),
  ].where((d) => !ocupados.contains(d)).toList();
}
