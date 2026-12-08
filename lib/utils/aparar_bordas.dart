import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Tira a borda vazia (transparente ou branca) em volta do desenho, pra foto de
/// produto e mascote ocuparem o espaço da arte. Devolve os bytes originais se
/// não há o que cortar ou se a imagem não abre. Função de topo: roda em `compute`.
Uint8List apararBordas(Uint8List bytes) {
  final img.Image? im;
  try {
    im = img.decodeImage(bytes);
  } catch (_) {
    return bytes;
  }
  if (im == null) return bytes;
  var x0 = im.width, y0 = im.height, x1 = -1, y1 = -1;
  for (final p in im) {
    final a = im.hasAlpha ? p.aNormalized : 1.0;
    final vazio = a < 0.06 || (p.rNormalized > 0.96 && p.gNormalized > 0.96 && p.bNormalized > 0.96);
    if (vazio) continue;
    x0 = math.min(x0, p.x);
    x1 = math.max(x1, p.x);
    y0 = math.min(y0, p.y);
    y1 = math.max(y1, p.y);
  }
  if (x1 < x0 || y1 < y0) return bytes;
  final folga = (math.max(x1 - x0, y1 - y0) * 0.015).round();
  x0 = math.max(0, x0 - folga);
  y0 = math.max(0, y0 - folga);
  x1 = math.min(im.width - 1, x1 + folga);
  y1 = math.min(im.height - 1, y1 + folga);
  if (x0 == 0 && y0 == 0 && x1 == im.width - 1 && y1 == im.height - 1) return bytes;
  return img.encodePng(img.copyCrop(im, x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1));
}
