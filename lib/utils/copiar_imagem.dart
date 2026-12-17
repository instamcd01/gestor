import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Copia uma imagem (por URL) pra área de transferência do Windows, pra colar
/// com Ctrl+V na conversa do WhatsApp (campanha manual com imagem, 17/12).
/// Usa o PowerShell do próprio Windows (System.Windows.Forms.Clipboard), sem
/// plugin. Baixa uma vez e guarda na pasta temporária. Devolve false se não
/// deu (web, Android ou erro) — aí a pessoa anexa à mão.
Future<bool> copiarImagemParaAreaDeTransferencia(String url) async {
  if (kIsWeb || !Platform.isWindows) return false;
  try {
    final dir = await getTemporaryDirectory();
    final nome = 'campanha-${url.hashCode.toUnsigned(32)}.jpg';
    final arq = File('${dir.path}${Platform.pathSeparator}$nome');
    if (!await arq.exists() || await arq.length() == 0) {
      final r = await http.get(Uri.parse(url));
      if (r.statusCode != 200 || r.bodyBytes.isEmpty) return false;
      await arq.writeAsBytes(r.bodyBytes, flush: true);
    }
    final caminho = arq.path.replaceAll("'", "''");
    final res = await Process.run('powershell', [
      '-NoProfile',
      '-STA',
      '-Command',
      "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; "
          "\$i=[System.Drawing.Image]::FromFile('$caminho'); [System.Windows.Forms.Clipboard]::SetImage(\$i); \$i.Dispose()",
    ]);
    return res.exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Baixa várias imagens numa pasta (Downloads\Ensaio de Natal\<pasta>) e copia os ARQUIVOS pra área de
/// transferência do Windows: na conversa do WhatsApp, Ctrl+V cola todas de uma vez (ensaio manual, 17/12).
/// [imagens] = nome do arquivo (sem extensão) → URL. Devolve a pasta, ou null se não deu (web/Android/erro).
Future<String?> baixarECopiarImagens(String pasta, Map<String, String> imagens) async {
  if (kIsWeb || !Platform.isWindows || imagens.isEmpty) return null;
  try {
    final base = await getDownloadsDirectory() ?? await getTemporaryDirectory();
    String limpo(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();
    final dir = Directory('${base.path}\\Ensaio de Natal\\${limpo(pasta)}');
    await dir.create(recursive: true);
    final arquivos = <String>[];
    for (final e in imagens.entries) {
      final r = await http.get(Uri.parse(e.value));
      if (r.statusCode != 200 || r.bodyBytes.isEmpty) continue;
      final f = File('${dir.path}\\${limpo(e.key)}.jpg');
      await f.writeAsBytes(r.bodyBytes, flush: true);
      arquivos.add(f.path);
    }
    if (arquivos.isEmpty) return null;
    final lista = arquivos.map((a) => "'${a.replaceAll("'", "''")}'").join(',');
    await Process.run('powershell', [
      '-NoProfile',
      '-STA',
      '-Command',
      "Add-Type -AssemblyName System.Windows.Forms; \$l=New-Object System.Collections.Specialized.StringCollection; "
          "foreach(\$a in @($lista)){[void]\$l.Add(\$a)}; [System.Windows.Forms.Clipboard]::SetFileDropList(\$l)",
    ]);
    return dir.path;
  } catch (_) {
    return null;
  }
}

/// Abre a pasta no Explorer (pra arrastar as fotos se o Ctrl+V não colar).
Future<void> abrirPasta(String caminho) async {
  if (!kIsWeb && Platform.isWindows) await Process.run('explorer', [caminho]);
}
