import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// A arte de um post. Com mais de uma imagem (carrossel), setas e "2 de 6":
/// no PC não dá pra arrastar com o mouse.
class ImagensPostSocial extends StatefulWidget {
  final List<String> urls;
  final ValueChanged<String>? onTrocar;
  const ImagensPostSocial(this.urls, {this.onTrocar, super.key});

  @override
  State<ImagensPostSocial> createState() => _ImagensPostSocialState();
}

class _ImagensPostSocialState extends State<ImagensPostSocial> {
  int _i = 0;

  void _ir(int i) {
    if (i < 0 || i >= widget.urls.length) return;
    setState(() => _i = i);
    widget.onTrocar?.call(widget.urls[i]);
  }

  @override
  Widget build(BuildContext context) {
    final imagem = CachedNetworkImage(
      imageUrl: widget.urls[_i],
      fit: BoxFit.contain,
      errorWidget: (_, __, ___) => const Icon(Icons.broken_image_outlined),
    );
    if (widget.urls.length == 1) return imagem;
    return GestureDetector(
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v != 0) _ir(v < 0 ? _i + 1 : _i - 1);
      },
      child: Column(children: [
        Expanded(child: Center(child: imagem)),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(
            tooltip: 'Imagem anterior',
            onPressed: _i == 0 ? null : () => _ir(_i - 1),
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(child: FittedBox(child: Text('${_i + 1} de ${widget.urls.length}'))),
          IconButton(
            tooltip: 'Próxima imagem',
            onPressed: _i == widget.urls.length - 1 ? null : () => _ir(_i + 1),
            icon: const Icon(Icons.chevron_right),
          ),
        ]),
      ]),
    );
  }
}
