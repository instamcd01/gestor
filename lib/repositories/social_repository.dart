import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../config/supabase_config.dart';
import '../models/post_social.dart';

/// Produto ou dica que pode virar arte em "Completar a semana".
class SugestaoSocial {
  final String chamada;
  final String texto;
  final String? produtoId;
  final String? imagemUrl;
  final String tema; // guardado em posts_conteudo.tema, pra não repetir dica

  const SugestaoSocial(
      {required this.chamada, required this.texto, required this.tema, this.produtoId, this.imagemUrl});
}

/// Agenda das redes sociais (`posts_conteudo`, uma linha por canal). Quem publica
/// é a Edge Function `social-publicar`; aqui só se planeja e aprova. RLS: dono/gerente.
class SocialRepository {
  static const _editaveis = ['pendente_aprovacao', 'aprovado', 'erro'];
  static const _bucket = 'conteudo-social';

  Future<List<PostSocial>> agenda() async {
    final desde = DateTime.now().subtract(const Duration(days: 15)).toUtc().toIso8601String();
    final data = await supabase
        .from('posts_conteudo')
        .select()
        .gte('agendado_para', desde)
        .not('status', 'in', '(planejado,recusado,cancelado)')
        .order('agendado_para')
        .limit(600);
    return PostSocial.agrupar((data as List).cast<Map<String, dynamic>>());
  }

  /// Reels agendados no servidor de vídeos (motor da Hype), só pra mostrar na agenda.
  /// Falha ou loja sem servidor de vídeos: lista vazia (a agenda continua servindo).
  Future<List<PostSocial>> reelsAgendados() async {
    try {
      final r = await supabase.functions.invoke('social-reels-agenda');
      final dados = r.data;
      if (dados is! List) return [];
      return [for (final i in dados.cast<Map<String, dynamic>>()) PostSocial.doServidorDeVideos(i)];
    } catch (_) {
      return [];
    }
  }

  Future<PostSocial?> buscar(String grupoId) async {
    final data = await supabase.from('posts_conteudo').select().eq('grupo_id', grupoId);
    return PostSocial.agrupar((data as List).cast<Map<String, dynamic>>()).firstOrNull;
  }

  Future<SocialConfig?> config() async {
    final r = await supabase.from('social_config').select().maybeSingle();
    return r == null ? null : SocialConfig.fromSupabase(r);
  }

  Future<void> salvarConfig(String empresaId, {bool? publicar, bool? lembrete, String? hora}) async {
    await supabase.from('social_config').update({
      if (publicar != null) 'publicar_ativo': publicar,
      if (lembrete != null) 'lembrete_ativo': lembrete,
      if (hora != null) 'hora_padrao': hora,
    }).eq('empresa_id', empresaId);
  }

  Future<List<PostInstagram>> publicados() async {
    final data =
        await supabase.from('social_instagram_posts').select().order('publicado_em', ascending: false).limit(200);
    return (data as List).map((r) => PostInstagram.fromSupabase(r as Map<String, dynamic>)).toList();
  }

  /// Endereço que aparece na arte.
  Future<String?> site(String empresaId) async {
    final r = await supabase.from('empresas').select('dominio_customizado').eq('id', empresaId).maybeSingle();
    final d = (r?['dominio_customizado'] as String?)?.trim();
    return d == null || d.isEmpty ? null : d.replaceFirst(RegExp(r'^(https?://)?(www\.)?'), '');
  }

  // --- ideias: linhas 'planejado' sem data ---------------------------------

  Future<List<Map<String, dynamic>>> ideias() async {
    final data = await supabase
        .from('posts_conteudo')
        .select('id, titulo, criado_em')
        .eq('status', 'planejado')
        .eq('formato', 'ideia')
        .order('criado_em', ascending: false);
    return (data as List).cast<Map<String, dynamic>>();
  }

  Future<void> criarIdeia(String empresaId, String texto) => supabase.from('posts_conteudo').insert({
        'empresa_id': empresaId,
        'pilar': 'engajamento',
        'formato': 'ideia',
        'canal': CanalSocial.stories,
        'status': 'planejado',
        'titulo': texto,
      });

  Future<void> excluirIdeia(String id) =>
      supabase.from('posts_conteudo').delete().eq('id', id).eq('status', 'planejado');

  // --- criar / mudar ---------------------------------------------------------

  Future<String> subirMidia(Uint8List bytes, {required String empresaId, required bool video}) async {
    final caminho = '$empresaId/social/${const Uuid().v4()}.${video ? 'mp4' : 'jpg'}';
    final storage = supabase.storage.from(_bucket);
    await storage.uploadBinary(caminho, bytes,
        fileOptions: FileOptions(contentType: video ? 'video/mp4' : 'image/jpeg'));
    return storage.getPublicUrl(caminho);
  }

  /// [midias]: link da mídia por canal. Quem cria pela tela já viu a arte: entra aprovado.
  Future<void> agendar({
    required String empresaId,
    required String titulo,
    required DateTime quando,
    required Map<String, String> midias,
    required String formato,
    String pilar = 'venda',
    String midiaTipo = 'imagem',
    String? legenda,
    String? produtoId,
    String? tema,
  }) async {
    final grupo = const Uuid().v4();
    await supabase.from('posts_conteudo').insert([
      for (final m in midias.entries)
        {
          'empresa_id': empresaId,
          'grupo_id': grupo,
          'canal': m.key,
          'midia_url': m.value,
          'midia_tipo': midiaTipo,
          'pilar': pilar,
          'formato': formato,
          'titulo': titulo,
          'tema': tema,
          'copy_texto': m.key == CanalSocial.feed ? legenda : null,
          'produto_id': produtoId,
          'agendado_para': quando.toUtc().toIso8601String(),
          'status': 'aprovado',
          'aprovado_em': DateTime.now().toUtc().toIso8601String(),
        },
    ]);
  }

  Future<void> aprovar(Iterable<String> grupos) async {
    await supabase
        .from('posts_conteudo')
        .update({'status': 'aprovado', 'aprovado_em': DateTime.now().toUtc().toIso8601String()})
        .inFilter('grupo_id', grupos.toList())
        .eq('status', 'pendente_aprovacao')
        .gt('agendado_para', DateTime.now().toUtc().toIso8601String());
  }

  /// Muda o horário do que ainda não saiu. O que deu erro volta pra fila; o que
  /// esperava ok continua esperando.
  Future<void> reagendar(PostSocial post, DateTime quando) async {
    final campos = {
      'agendado_para': quando.toUtc().toIso8601String(),
      'erro': null,
      'tentativas': 0,
      'meta_container_id': null,
    };
    for (final status in _editaveis) {
      await supabase
          .from('posts_conteudo')
          .update({...campos, if (status == 'erro') 'status': 'aprovado'})
          .eq('grupo_id', post.grupoId)
          .eq('status', status);
    }
  }

  Future<void> recusar(String grupoId) => supabase
      .from('posts_conteudo')
      .update({'status': 'recusado'})
      .eq('grupo_id', grupoId)
      .inFilter('status', [..._editaveis, 'avisado']);

  Future<void> marcarStatusPostado(String grupoId) => supabase
      .from('posts_conteudo')
      .update({'status': 'publicado', 'publicado_em': DateTime.now().toUtc().toIso8601String()})
      .eq('grupo_id', grupoId)
      .eq('canal', CanalSocial.status);

  // --- completar a semana ----------------------------------------------------

  static const _chamadas = [
    'Esse sai muito aqui',
    'Já olhou o pote hoje?',
    'Pede que a gente leva',
    'Tá acabando aí?',
    'Favorito da clientela',
    'Seu pet aprova',
    'Um mimo pra hoje',
  ];

  /// Nome curto pra caber na arte: sem o fabricante do fim.
  static String nomeCurto(String nome) => nome.split(RegExp(r'\s+[–—-]\s+')).first.trim();

  /// Primeiras frases inteiras até [limite] letras (nunca corta no meio).
  static String? frasesQueCabem(String texto, {int limite = 130}) {
    var r = '';
    for (final m in RegExp(r'[^.!?]+[.!?]+').allMatches(texto)) {
      final nova = '$r ${m.group(0)!.trim()}'.trim();
      if (nova.length > limite) break;
      r = nova;
    }
    // Uma palavra só ("Verdade.") não explica nada.
    return r.length < 30 ? null : r;
  }

  /// Sugestões pros dias vazios: mais vendidos com estoque, sem repetir categoria
  /// em seguida, e uma dica do site a cada três dias.
  Future<List<SugestaoSocial>> sugerir(int quantidade) async {
    if (quantidade <= 0) return [];
    final (produtos, dicas, usadas) = await (
      supabase.rpc('social_sugerir_produtos',
          params: {'p_limite': 60}).then((r) => (r as List).cast<Map<String, dynamic>>()),
      supabase
          .from('conteudos_guia')
          .select('id, titulo, resposta_curta')
          .eq('status', 'publicado')
          .then((r) => (r as List).cast<Map<String, dynamic>>()),
      supabase
          .from('posts_conteudo')
          .select('tema')
          .like('tema', 'dica:%')
          .gte('agendado_para', DateTime.now().subtract(const Duration(days: 60)).toUtc().toIso8601String())
          .then((r) => {for (final l in r as List) l['tema'] as String}),
    ).wait;
    return montarSugestoes(quantidade, produtos, [
      for (final d in dicas)
        if (!usadas.contains('dica:${d['id']}')) d,
    ]);
  }

  static List<SugestaoSocial> montarSugestoes(
      int quantidade, List<Map<String, dynamic>> produtos, List<Map<String, dynamic>> dicas) {
    // Remédio não entra sozinho na propaganda, e granel não tem foto que represente.
    final naoServe =
        RegExp(r'granel|antipulga|verm[ií]f|farm[aá]c|medica|rem[eé]dio|antibi|comprimido', caseSensitive: false);
    final fila = [
      for (final p in produtos)
        if (!naoServe.hasMatch('${p['nome']} ${p['categoria']}')) p,
    ];
    final prontas = [
      for (final d in dicas)
        if (frasesQueCabem(d['resposta_curta'] as String? ?? '') case final String texto)
          SugestaoSocial(
            chamada: (d['titulo'] as String).replaceAll(RegExp(r'\s*\(.*\)$'), '').split(RegExp(r'(?<=\?)\s')).first,
            texto: texto,
            tema: 'dica:${d['id']}',
          ),
    ];
    final r = <SugestaoSocial>[];
    final usos = <String, int>{};
    String? ultima;
    while (r.length < quantidade && (fila.isNotEmpty || prontas.isNotEmpty)) {
      if (prontas.isNotEmpty && (r.length % 3 == 1 || fila.isEmpty)) {
        r.add(prontas.removeAt(0));
        continue;
      }
      if (fila.isEmpty) break;
      // Menos usada primeiro (a lista já vem por venda), evitando a de ontem.
      String cat(Map<String, dynamic> p) => (p['categoria'] as String?) ?? '';
      var melhor = fila.first;
      int peso(Map<String, dynamic> p) => (usos[cat(p)] ?? 0) * 2 + (cat(p) == ultima ? 1 : 0);
      for (final p in fila) {
        if (peso(p) < peso(melhor)) melhor = p;
      }
      fila.remove(melhor);
      ultima = cat(melhor);
      usos[ultima] = (usos[ultima] ?? 0) + 1;
      r.add(SugestaoSocial(
        chamada: _chamadas[r.length % _chamadas.length],
        texto: nomeCurto(melhor['nome'] as String),
        produtoId: melhor['produto_id'] as String,
        imagemUrl: melhor['imagem_url'] as String,
        tema: 'produto',
      ));
    }
    return r;
  }
}
