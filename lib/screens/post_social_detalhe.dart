import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/post_social.dart';
import '../repositories/social_repository.dart';
import '../widgets/aviso_banner.dart';
import '../widgets/imagens_post_social.dart';
import 'redes_sociais_screen.dart' show diaCurto, horaCurta;

/// Dia e hora, nunca no passado.
Future<DateTime?> escolherQuando(BuildContext context, DateTime atual) async {
  final agora = DateTime.now();
  final dia = await showDatePicker(
    context: context,
    initialDate: atual.isBefore(agora) ? agora : atual,
    firstDate: agora,
    lastDate: agora.add(const Duration(days: 120)),
  );
  if (dia == null || !context.mounted) return null;
  final hora = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(atual));
  if (hora == null) return null;
  final quando = DateTime(dia.year, dia.month, dia.day, hora.hour, hora.minute);
  if (quando.isBefore(DateTime.now())) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Esse horário já passou. Escolha outro.')));
    }
    return null;
  }
  return quando;
}

/// Um post da agenda: ver, aprovar, mudar o horário, tirar ou pôr no status.
Future<void> mostrarPostSocial(BuildContext context, PostSocial post) =>
    showDialog(context: context, builder: (_) => _PostSocialDialog(post));

class _PostSocialDialog extends StatefulWidget {
  final PostSocial post;
  const _PostSocialDialog(this.post);

  @override
  State<_PostSocialDialog> createState() => _PostSocialDialogState();
}

class _PostSocialDialogState extends State<_PostSocialDialog> {
  final _repo = SocialRepository();
  Uint8List? _arquivo;
  bool _ocupado = false;
  String? _erro;

  PostSocial get p => widget.post;

  /// Mídia do status, se tiver; senão a primeira. No carrossel, a que está na tela.
  late String? _url = p.canalStatus?.midiaUrl ?? p.imagens.firstOrNull;

  @override
  void initState() {
    super.initState();
    _baixar();
  }

  /// Já baixa ao abrir: no navegador, compartilhar só funciona logo depois do toque.
  Future<void> _baixar() async {
    final url = _url;
    if (url == null) return;
    try {
      final r = await http.get(Uri.parse(url));
      if (mounted && url == _url && r.statusCode == 200) setState(() => _arquivo = r.bodyBytes);
    } catch (e) {
      debugPrint('Erro ao baixar a mídia do post: $e');
      if (mounted) setState(() => _erro = 'Não consegui baixar a arte. Confira a internet e abra de novo.');
    }
  }

  void _trocarImagem(String url) {
    setState(() {
      _url = url;
      _arquivo = null;
      _erro = null;
    });
    _baixar();
  }

  Future<void> _fazer(Future<void> Function() acao, {bool fechar = true}) async {
    setState(() {
      _ocupado = true;
      _erro = null;
    });
    try {
      await acao();
      if (mounted && fechar) {
        Navigator.pop(context);
        return;
      }
    } catch (e) {
      debugPrint('Erro no post: $e');
      if (mounted) setState(() => _erro = 'Não deu certo. Tente de novo.');
    }
    if (mounted) setState(() => _ocupado = false);
  }

  Future<void> _compartilhar() async {
    final nome = p.video ? 'post.mp4' : 'post.jpg';
    // Desktop: o painel de compartilhar do sistema abre sem destino pro Gestor.
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      await FilePicker.platform.saveFile(
        dialogTitle: 'Salvar',
        fileName: nome,
        type: FileType.custom,
        allowedExtensions: [p.video ? 'mp4' : 'jpg'],
        bytes: _arquivo!,
      );
      return;
    }
    await SharePlus.instance.share(ShareParams(
      files: [XFile.fromData(_arquivo!, name: nome, mimeType: p.video ? 'video/mp4' : 'image/jpeg')],
      fileNameOverrides: [nome],
    ));
  }

  Future<void> _mudarHorario() async {
    final quando = await escolherQuando(context, p.quando!);
    if (quando != null && mounted) await _fazer(() => _repo.reagendar(p, quando));
  }

  @override
  Widget build(BuildContext context) {
    final status = p.canalStatus;
    final faltaStatus = status != null && const ['avisado', 'aprovado'].contains(status.status);
    return AlertDialog(
      title: Text(p.titulo),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_url != null)
              SizedBox(
                height: 340,
                child: p.video
                    ? Center(
                        child: OutlinedButton.icon(
                          onPressed: () => launchUrl(Uri.parse(_url!), mode: LaunchMode.externalApplication),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Ver o vídeo'),
                        ),
                      )
                    : ImagensPostSocial(
                        p.midiasExtra.isEmpty ? [_url!] : p.imagens,
                        onTrocar: _trocarImagem,
                      ),
              ),
            const SizedBox(height: 12),
            Text('${diaCurto(p.quando!)} às ${horaCurta(p.quando!)} · ${p.situacao}', textAlign: TextAlign.center),
            if (p.legenda != null && p.legenda!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(p.legenda!, style: Theme.of(context).textTheme.bodySmall),
              ),
            for (final c in p.canais.where((c) => c.erro != null && c.status == 'erro'))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AvisoBanner(tipo: TipoAviso.erro, texto: '${CanalSocial.rotulo(c.canal)}: ${c.erro}'),
              ),
            if (_erro != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AvisoBanner(tipo: TipoAviso.erro, texto: _erro!),
              ),
            const SizedBox(height: 12),
            if (p.pendente && p.quando!.isAfter(DateTime.now())) ...[
              FilledButton.icon(
                onPressed: _ocupado ? null : () => _fazer(() => _repo.aprovar([p.grupoId])),
                icon: const Icon(Icons.check),
                label: const Text('Aprovar'),
              ),
              const SizedBox(height: 8),
            ],
            FilledButton.tonalIcon(
              onPressed: _ocupado || _arquivo == null ? null : () => _fazer(_compartilhar, fechar: false),
              icon: const Icon(Icons.ios_share),
              label: Text(faltaStatus ? 'Pôr no status do WhatsApp' : 'Compartilhar ou salvar'),
            ),
            if (faltaStatus) ...[
              const SizedBox(height: 4),
              Text('No celular, escolha WhatsApp e depois Meu status.',
                  textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
              TextButton.icon(
                onPressed: _ocupado ? null : () => _fazer(() => _repo.marcarStatusPostado(p.grupoId)),
                icon: const Icon(Icons.done_all),
                label: const Text('Já postei no status'),
              ),
            ],
            if (p.editavel)
              TextButton.icon(
                onPressed: _ocupado ? null : _mudarHorario,
                icon: const Icon(Icons.schedule),
                label: Text(p.comErro ? 'Tentar de novo em outro horário' : 'Mudar dia ou horário'),
              ),
            if (p.editavel || p.esperandoStatus)
              TextButton.icon(
                onPressed: _ocupado ? null : () => _fazer(() => _repo.recusar(p.grupoId)),
                icon: const Icon(Icons.delete_outline),
                label: Text(p.jaSaiu ? 'Tirar o que falta da agenda' : 'Tirar da agenda'),
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Fechar'))],
    );
  }
}
