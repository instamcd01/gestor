import 'package:flutter_test/flutter_test.dart';
import 'package:gestor/utils/ordem_entregas.dart';

void main() {
  final saida = DateTime(2026, 12, 8, 18);
  OrdemEntregas ordem(List<ParadaEntrega> p) => melhorOrdemEntregas(lojaLat: 0, lojaLon: 0, paradas: p, saida: saida);

  test('sem entregas não quebra', () => expect(ordem([]).ids, isEmpty));

  test('entrega atrasável vai primeiro quando o desvio é pequeno', () {
    // A e B em lados opostos: a volta tem o mesmo km nos dois sentidos; o prazo decide.
    final r = ordem([
      const ParadaEntrega('a', 0, 0.02),
      ParadaEntrega('b', 0, -0.02, prazo: saida.add(const Duration(minutes: 12))),
    ]);
    expect(r.ids, ['b', 'a']);
    expect(r.chegadas['b']!.isBefore(r.chegadas['a']!), isTrue);
  });

  test('prazo já vencido também puxa a entrega pra frente', () {
    final r = ordem([
      const ParadaEntrega('a', 0, 0.02),
      ParadaEntrega('b', 0, -0.02, prazo: saida.subtract(const Duration(minutes: 5))),
    ]);
    expect(r.ids.first, 'b');
  });

  test('12 paradas em círculo: passa por todas uma vez, sem cruzar o mapa', () {
    const pts = [(3, 0), (3, 1), (3, 2), (3, 3), (2, 3), (1, 3), (0, 3), (0, 2), (0, 1), (2, 0), (1, 0), (1, 1)];
    final r = ordem([for (final (i, p) in pts.indexed) ParadaEntrega('$i', p.$1 * 0.01, p.$2 * 0.01)]);
    expect(r.ids.toSet().length, 12);
    expect(r.km, lessThan(14.5 * 1.112 * 1.55)); // volta ideal ~13–14 passos da grade
  });

  test('links do Google Maps: até 10 entregas por link', () {
    List<Uri> l(int n) => linksGoogleMaps([for (var i = 1; i <= n; i++) (lat: i.toDouble(), lon: 0.0)]);
    expect(l(10).length, 1);
    expect(l(10).single.queryParameters['waypoints']!.split('|').length, 9);
    expect(l(11).length, 2);
  });

  test('links do Google Maps de 4 em 4 (navegador do celular), na ordem', () {
    final l = linksGoogleMaps([for (var i = 1; i <= 5; i++) (lat: i.toDouble(), lon: 0.0)], porLink: 4);
    expect(l.length, 2);
    expect(l[0].queryParameters['waypoints'], '1.0,0.0|2.0,0.0|3.0,0.0');
    expect(l[0].queryParameters['destination'], '4.0,0.0');
    expect(l[1].queryParameters['destination'], '5.0,0.0');
    expect(l[1].queryParameters.containsKey('waypoints'), isFalse);
  });
}
