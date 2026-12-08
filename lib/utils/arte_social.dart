import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../providers/branding_provider.dart';
import '../widgets/arte_social_widget.dart';
import 'aparar_bordas.dart';

/// Baixa uma imagem. null se falhar ou não abrir (a arte sai sem ela).
Future<Uint8List?> baixarImagem(String? url, {bool aparar = false}) async {
  if (url == null || url.isEmpty) return null;
  try {
    final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200 || r.bodyBytes.isEmpty) return null;
    return aparar ? await compute(apararBordas, r.bodyBytes) : r.bodyBytes;
  } catch (e) {
    debugPrint('Erro ao baixar imagem da arte: $e');
    return null;
  }
}

/// Logo e mascote do Kit de Marca, prontos pra entrar na arte.
class MarcaArte {
  final Uint8List? logo;
  final Uint8List? mascote;
  const MarcaArte({this.logo, this.mascote});

  static Future<MarcaArte> carregar(BrandingProvider b) async {
    String? url(String tipo) => b.ativosDeMarcaPorTipo(tipo).firstOrNull?.url;
    final (logo, mascote) = await (
      baixarImagem(url('nome_loja_imagem') ?? url('logo_completa')),
      baixarImagem(url('mascote'), aparar: true),
    ).wait;
    return MarcaArte(logo: logo, mascote: mascote);
  }
}

/// De 1 a 25/12 a arte nasce com cara de Natal.
TemaArte temaDoDia(DateTime d) => d.month == 12 && d.day <= 25 ? TemaArte.natal : TemaArte.marca;

Uint8List _paraJpg(({Uint8List rgba, int largura, int altura}) a) => img.encodeJpg(
      img.Image.fromBytes(width: a.largura, height: a.altura, bytes: a.rgba.buffer, numChannels: 4),
      quality: 92,
    );

/// Captura a arte em JPG (o Instagram não aceita PNG).
Future<Uint8List> capturarArte(GlobalKey chave) async {
  await WidgetsBinding.instance.endOfFrame;
  final caixa = chave.currentContext!.findRenderObject() as RenderRepaintBoundary;
  final imagem = await caixa.toImage(pixelRatio: ArteSocialWidget.pixelRatio);
  final dados = await imagem.toByteData(format: ui.ImageByteFormat.rawRgba);
  final (largura, altura) = (imagem.width, imagem.height);
  imagem.dispose();
  return compute(_paraJpg, (rgba: dados!.buffer.asUint8List(), largura: largura, altura: altura));
}
