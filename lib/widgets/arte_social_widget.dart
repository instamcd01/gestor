import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Visual da arte. `marca` usa a cor da loja; `natal` é vermelho com neve.
enum TemaArte { marca, natal }

/// Story/status (9:16) ou feed (4:5, o maior que o Instagram mostra no feed).
enum FormatoArte {
  story(360, 640),
  feed(360, 450);

  final double largura;
  final double altura;
  const FormatoArte(this.largura, this.altura);
}

/// Arte pronta pra Instagram e status do WhatsApp, montada com os dados da
/// loja. Capturada com pixelRatio 3 sai em 1080×1920 (story) ou 1080×1350
/// (feed). Foto, mascote e logo chegam já baixados: a captura é na hora, e
/// imagem ainda carregando sairia em branco. Cores e fontes são fixas porque a
/// imagem sai do app. No story, o topo e a base ficam livres de texto: é onde o
/// Instagram põe o nome do perfil e a caixa de resposta.
class ArteSocialWidget extends StatelessWidget {
  final FormatoArte formato;
  final TemaArte tema;
  final Color corMarca;

  /// Frase grande do topo. A única coisa que precisa ser lida em 2 segundos.
  final String chamada;

  /// Com foto: nome do produto. Sem foto: o recado.
  final String texto;
  final Uint8List? foto;
  final Uint8List? mascote;
  final Uint8List? logo;
  final String nomeLoja;

  /// Pra onde a pessoa vai (o site). Story de robô não tem figurinha de link.
  final String? site;

  const ArteSocialWidget({
    super.key,
    required this.chamada,
    required this.texto,
    required this.corMarca,
    required this.nomeLoja,
    this.formato = FormatoArte.story,
    this.tema = TemaArte.marca,
    this.foto,
    this.mascote,
    this.logo,
    this.site,
  });

  static const pixelRatio = 3.0;
  static const _tinta = Color(0xFF1E1E24);
  static const _dourado = Color(0xFFFFD23F);
  static const _vermelho = Color(0xFFC8102E);
  static const _vermelhoEscuro = Color(0xFF7E0A1E);

  bool get _natal => tema == TemaArte.natal;
  bool get _story => formato == FormatoArte.story;

  /// A cor da loja escurecida até o texto branco ler bem por cima (contraste ≥ 4,5).
  static Color corFundo(Color marca) {
    var hsl = HSLColor.fromColor(marca);
    while (1.05 / (hsl.toColor().computeLuminance() + 0.05) < 4.5 && hsl.lightness > 0.05) {
      hsl = hsl.withLightness((hsl.lightness - 0.02).clamp(0.0, 1.0));
    }
    return hsl.toColor();
  }

  @override
  Widget build(BuildContext context) {
    final fundo = _natal ? _vermelho : corFundo(corMarca);
    final fundoEscuro = _natal ? _vermelhoEscuro : Color.lerp(fundo, Colors.black, 0.42)!;
    final destaque = _natal ? _vermelho : fundo;

    return Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery.withNoTextScaling(
        child: SizedBox(
          width: formato.largura,
          height: formato.altura,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(center: const Alignment(0, -0.35), radius: 1.1, colors: [fundo, fundoEscuro]),
            ),
            child: Stack(
              children: [
                Positioned.fill(child: CustomPaint(painter: _natal ? const _Neve() : _Patas(Colors.white.withValues(alpha: 0.07)))),
                Padding(
                  padding: _story ? const EdgeInsets.fromLTRB(24, 62, 24, 66) : const EdgeInsets.fromLTRB(24, 22, 24, 20),
                  child: Column(
                    children: [
                      SizedBox(
                        height: _story ? 104 : 80,
                        width: double.infinity,
                        child: _Ajustado(
                          chamada,
                          maximo: _story ? 44 : 36,
                          minimo: 20,
                          linhas: 3,
                          estilo: TextStyle(
                            fontFamily: 'Baloo2',
                            fontWeight: FontWeight.w800,
                            height: 1.05,
                            color: _natal ? _dourado : Colors.white,
                          ),
                        ),
                      ),
                      SizedBox(height: _story ? 14 : 8),
                      Expanded(child: foto != null ? _cartaoProduto() : _cartaoRecado(destaque)),
                      SizedBox(height: _story ? 18 : 12),
                      _rodape(destaque),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  BoxDecoration get _cartao => BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: _natal ? Border.all(color: _dourado, width: 3) : null,
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 18, offset: Offset(0, 8))],
      );

  Widget _cartaoProduto() => Container(
        width: double.infinity,
        decoration: _cartao,
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
        child: Column(
          children: [
            Expanded(child: Image.memory(foto!, fit: BoxFit.contain, filterQuality: FilterQuality.high)),
            const SizedBox(height: 10),
            SizedBox(
              height: _story ? 64 : 46,
              width: double.infinity,
              child: _Ajustado(
                texto,
                maximo: _story ? 21 : 18,
                minimo: 12,
                linhas: _story ? 3 : 2,
                estilo: const TextStyle(fontFamily: 'Nunito', fontWeight: FontWeight.w800, height: 1.18, color: _tinta),
              ),
            ),
          ],
        ),
      );

  Widget _cartaoRecado(Color destaque) => Column(
        children: [
          if (mascote != null) ...[
            Expanded(flex: _story ? 12 : 9, child: Image.memory(mascote!, fit: BoxFit.contain, filterQuality: FilterQuality.high)),
            SizedBox(height: _story ? 12 : 8),
          ],
          Expanded(
            flex: _story ? 11 : 10,
            child: Container(
              width: double.infinity,
              decoration: _cartao,
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: _story ? 10 : 8),
              child: _Ajustado(
                texto,
                maximo: 28,
                minimo: 12,
                linhas: 8,
                estilo: const TextStyle(fontFamily: 'Nunito', fontWeight: FontWeight.w800, height: 1.2, color: _tinta),
              ),
            ),
          ),
        ],
      );

  Widget _rodape(Color destaque) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (site != null && site!.isNotEmpty)
            Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: _story ? 9 : 7),
              decoration: BoxDecoration(color: _natal ? _dourado : Colors.white, borderRadius: BorderRadius.circular(40)),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Peça em $site',
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: 'Baloo2',
                    fontWeight: FontWeight.w800,
                    fontSize: 20,
                    height: 1.2,
                    color: _natal ? _vermelhoEscuro : destaque,
                  ),
                ),
              ),
            ),
          SizedBox(height: _story ? 12 : 8),
          SizedBox(
            height: _story ? 34 : 24,
            child: logo != null
                ? Image.memory(logo!, fit: BoxFit.contain, filterQuality: FilterQuality.high)
                : FittedBox(
                    child: Text(
                      nomeLoja,
                      style: const TextStyle(fontFamily: 'Baloo2', fontWeight: FontWeight.w800, fontSize: 22, color: Colors.white),
                    ),
                  ),
          ),
        ],
      );
}

/// Texto centralizado no maior tamanho que cabe na caixa, sem cortar palavra.
class _Ajustado extends StatelessWidget {
  final String texto;
  final double maximo;
  final double minimo;
  final int linhas;
  final TextStyle estilo;

  const _Ajustado(this.texto, {required this.maximo, required this.minimo, required this.linhas, required this.estilo});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, limites) {
          var tamanho = maximo;
          final maiorPalavra = texto.split(RegExp(r'\s+')).fold('', (a, b) => b.length > a.length ? b : a);
          bool cabe(double t) {
            final e = estilo.copyWith(fontSize: t);
            final bloco = TextPainter(
              text: TextSpan(text: texto, style: e),
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              maxLines: linhas,
            )..layout(maxWidth: limites.maxWidth);
            final palavra = TextPainter(text: TextSpan(text: maiorPalavra, style: e), textDirection: TextDirection.ltr)..layout();
            final ok = !bloco.didExceedMaxLines && bloco.height <= limites.maxHeight && palavra.width <= limites.maxWidth;
            bloco.dispose();
            palavra.dispose();
            return ok;
          }

          while (tamanho > minimo && !cabe(tamanho)) {
            tamanho -= 1;
          }
          return Center(
            child: Text(
              texto,
              textAlign: TextAlign.center,
              maxLines: linhas,
              overflow: TextOverflow.ellipsis,
              // Sem herdar nada do tema do app: o espaço entre letras dele não entra na conta
              // do `cabe` e a frase sairia cortada.
              style: estilo.copyWith(fontSize: tamanho, inherit: false, textBaseline: TextBaseline.alphabetic),
            ),
          );
        },
      );
}

class _Neve extends CustomPainter {
  const _Neve();

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.Random(11); // sempre a mesma neve
    for (var i = 0; i < 70; i++) {
      canvas.drawCircle(
        Offset(r.nextDouble() * size.width, r.nextDouble() * size.height),
        1 + r.nextDouble() * 2.4,
        Paint()..color = Colors.white.withValues(alpha: 0.25 + r.nextDouble() * 0.5),
      );
    }
  }

  @override
  bool shouldRepaint(_Neve old) => false;
}

class _Patas extends CustomPainter {
  final Color cor;
  const _Patas(this.cor);

  @override
  void paint(Canvas canvas, Size size) {
    final tinta = Paint()..color = cor;
    const pontos = [(0.1, 0.07, 26.0, -0.4), (0.9, 0.2, 34.0, 0.5), (0.06, 0.5, 30.0, 0.3), (0.94, 0.62, 26.0, -0.3), (0.12, 0.93, 36.0, 0.4), (0.86, 0.95, 24.0, -0.5)];
    for (final (x, y, t, giro) in pontos) {
      canvas.save();
      canvas.translate(x * size.width, y * size.height);
      canvas.rotate(giro);
      canvas.drawOval(Rect.fromCenter(center: Offset(0, t * 0.35), width: t * 1.1, height: t * 0.9), tinta);
      for (final (dx, dy) in const [(-0.62, -0.2), (-0.22, -0.55), (0.22, -0.55), (0.62, -0.2)]) {
        canvas.drawOval(Rect.fromCenter(center: Offset(dx * t, dy * t), width: t * 0.34, height: t * 0.46), tinta);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Patas old) => old.cor != cor;
}
