import 'dart:math' as math;

/// Melhor ordem pras entregas que a própria loja faz (Painel de Entregas).
///
/// Conta feita no aparelho, sem Google (sem custo e sem depender dele): linha
/// reta × [fatorRota]. É estimativa pra decidir a ordem, não a distância real;
/// o caminho de rua quem dá é o Google Maps, na hora de navegar.
class ParadaEntrega {
  final String id;
  final double lat;
  final double lon;

  /// Fim do prazo prometido ao cliente; null = sem prazo.
  final DateTime? prazo;
  const ParadaEntrega(this.id, this.lat, this.lon, {this.prazo});
}

class OrdemEntregas {
  final List<String> ids;

  /// Loja → todas as paradas → loja (estimado).
  final double km;

  /// Chegada estimada em cada parada, saindo da loja em `saida`.
  final Map<String, DateTime> chegadas;
  const OrdemEntregas(this.ids, this.km, this.chegadas);
}

double _linhaReta(double lat1, double lon1, double lat2, double lon2) {
  const raio = 6371.0;
  double rad(double g) => g * math.pi / 180;
  final a = math.pow(math.sin(rad(lat2 - lat1) / 2), 2) +
      math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(rad(lon2 - lon1) / 2), 2);
  return 2 * raio * math.asin(math.min(1, math.sqrt(a)));
}

/// Menor volta (saindo e voltando pra loja), pesando atraso: cada minuto depois
/// do prazo vale [kmPorMinutoAtraso] km, então um desvio pequeno é aceito pra
/// não atrasar ninguém. Até 7 paradas testa todas as ordens; acima disso parte
/// da mais próxima e melhora trocando/invertendo trechos.
OrdemEntregas melhorOrdemEntregas({
  required double lojaLat,
  required double lojaLon,
  required List<ParadaEntrega> paradas,
  required DateTime saida,
  double fatorRota = 1.55,
  double minPorKm = 2.5,
  double minPorParada = 3,
  double kmPorMinutoAtraso = 0.5,
}) {
  final n = paradas.length;
  if (n == 0) return const OrdemEntregas([], 0, {});

  // d[i][j]: índice n = loja
  final lats = [for (final p in paradas) p.lat, lojaLat];
  final lons = [for (final p in paradas) p.lon, lojaLon];
  final d = [
    for (var i = 0; i <= n; i++)
      [for (var j = 0; j <= n; j++) i == j ? 0.0 : _linhaReta(lats[i], lons[i], lats[j], lons[j]) * fatorRota],
  ];
  final prazoMin = [for (final p in paradas) p.prazo == null ? null : p.prazo!.difference(saida).inSeconds / 60];

  double custo(List<int> ordem) {
    var km = 0.0, minutos = 0.0, atraso = 0.0, atual = n;
    for (final i in ordem) {
      km += d[atual][i];
      minutos += d[atual][i] * minPorKm;
      final prazo = prazoMin[i];
      if (prazo != null && minutos > prazo) atraso += minutos - math.max(prazo, 0);
      minutos += minPorParada;
      atual = i;
    }
    return km + d[atual][n] + atraso * kmPorMinutoAtraso;
  }

  var melhor = <int>[];
  var melhorCusto = double.infinity;
  void testar(List<int> ordem) {
    final c = custo(ordem);
    if (c < melhorCusto - 1e-9) {
      melhorCusto = c;
      melhor = [...ordem];
    }
  }

  if (n <= 7) {
    void permutar(List<int> feito, List<int> resto) {
      if (resto.isEmpty) return testar(feito);
      for (final i in resto) {
        permutar([...feito, i], [for (final x in resto) if (x != i) x]);
      }
    }

    permutar(const [], [for (var i = 0; i < n; i++) i]);
  } else {
    final resto = {for (var i = 0; i < n; i++) i};
    final inicio = <int>[];
    var atual = n;
    while (resto.isNotEmpty) {
      final prox = resto.reduce((a, b) => d[atual][a] <= d[atual][b] ? a : b);
      inicio.add(prox);
      resto.remove(prox);
      atual = prox;
    }
    testar(inicio);
    var antes = double.infinity;
    while (melhorCusto < antes - 1e-9) {
      antes = melhorCusto;
      final base = [...melhor];
      for (var i = 0; i < n; i++) {
        for (var j = 0; j < n; j++) {
          if (i == j) continue;
          final movida = [...base];
          movida.insert(j, movida.removeAt(i));
          testar(movida);
          if (i < j) testar([...base.sublist(0, i), ...base.sublist(i, j + 1).reversed, ...base.sublist(j + 1)]);
        }
      }
    }
  }

  var km = 0.0, minutos = 0.0, atual = n;
  final chegadas = <String, DateTime>{};
  for (final i in melhor) {
    km += d[atual][i];
    minutos += d[atual][i] * minPorKm;
    chegadas[paradas[i].id] = saida.add(Duration(seconds: (minutos * 60).round()));
    minutos += minPorParada;
    atual = i;
  }
  return OrdemEntregas([for (final i in melhor) paradas[i].id], km + d[atual][n], chegadas);
}

/// Links do Google Maps com as paradas NA ORDEM dada. Sem origem: o Maps parte
/// de onde o celular está. Limite do Google: 9 paradas intermediárias no aplicativo
/// e no PC (10 entregas), só 3 no navegador do celular (4 entregas).
List<Uri> linksGoogleMaps(List<({double lat, double lon})> pontos, {int porLink = 10}) {
  final links = <Uri>[];
  for (var i = 0; i < pontos.length; i += porLink) {
    final parte = pontos.sublist(i, math.min(i + porLink, pontos.length));
    String txt(({double lat, double lon}) p) => '${p.lat},${p.lon}';
    links.add(Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': txt(parte.last),
      if (parte.length > 1) 'waypoints': parte.sublist(0, parte.length - 1).map(txt).join('|'),
      'travelmode': 'driving',
    }));
  }
  return links;
}
