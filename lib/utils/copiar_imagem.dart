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
