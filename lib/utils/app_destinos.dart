import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/modulo.dart';
import '../models/produto.dart';
import '../providers/historico_vendas_provider.dart';
import '../providers/modulo_provider.dart';
import '../providers/notificacao_provider.dart';
import '../providers/produto_provider.dart';
import '../providers/tarefa_provider.dart';
import '../screens/chefe_gabinete_screen.dart';
import '../screens/clientes_hub_screen.dart';
import '../screens/configuracoes_screen.dart';
import '../screens/desempenho_hub_screen.dart';
import '../screens/painel_entregas_screen.dart';
import '../screens/financas_screen.dart';
import '../screens/fila_pedidos_screen.dart';
import '../screens/historico_vendas_screen.dart';
import '../screens/inicio_screen.dart';
import '../screens/kits_screen.dart';
import '../screens/notificacoes_screen.dart';
import '../screens/planejamento_screen.dart';
import '../screens/produtos_screen.dart';
import '../screens/redes_sociais_screen.dart';
import '../screens/usuarios_screen.dart';
import '../screens/vendas_screen.dart';

bool _produtoComEstoqueBaixo(Produto p) =>
    p.ativo && p.estoqueMinimo > 0 && p.estoqueAtual > 0 && p.estoqueAtual <= p.estoqueMinimo;

/// Um destino de navegação principal do app (usado tanto pelo shell de
/// Drawer quanto pelo de Sidebar) — fonte única, evita a lista duplicada
/// que existia manualmente entre o Grid e o Drawer da Home.
/// Troca a seção da barra lateral (PC/tablet) pelo título do destino, ex.
/// 'Vender'. Quem preenche é o `SidebarHomeShell` enquanto a barra está na
/// tela; null no celular. Devolve false se o destino não está no menu.
/// Usado pelos atalhos do Início: abrir a tela por cima cobria a barra e,
/// no Vender do PC (sem seta de voltar), não dava pra sair.
bool Function(String titulo)? irParaSecaoDoMenu;

/// Abre um item específico na seção do menu (clique na lista do Início no PC):
/// quem pede preenche o id e leva até a seção; a tela de lá limpa os filtros
/// que esconderiam o item, seleciona e esvazia.
final pedidoParaAbrir = ValueNotifier<String?>(null);
final produtoParaAbrir = ValueNotifier<String?>(null);

class AppDestino {
  final String titulo;
  final IconData icone;
  final WidgetBuilder builder;

  /// Contagem pro badge do ícone (ex: pedidos em andamento, estoque baixo,
  /// notificações não lidas) — null ou 0 não mostra nada.
  final int Function(BuildContext context)? contador;

  /// Quais papéis veem este destino no menu — null significa "todos".
  /// Isso é só conveniência de UI (esconder o que a pessoa não deveria
  /// nem precisar ver); a proteção de verdade é RLS/trigger no banco,
  /// que já existe pras telas sensíveis (Finanças/Usuários acessam dados
  /// que o papel restrito já não consegue ler ou alterar de qualquer jeito).
  final List<String>? papeisPermitidos;

  /// Módulos (ver [Modulos]) que liberam este destino — null significa
  /// "base", toda loja tem. Com mais de um, basta QUALQUER um estar ativo.
  final List<String>? modulos;

  /// true = só na loja que tem o chefe de gabinete (ver `NotificacaoProvider.temChefe`).
  final bool soComChefe;

  /// Tecla que abre este destino no PC (barra lateral), ex. F2 = Vender.
  final LogicalKeyboardKey? atalho;

  /// true = a tela tem alteração não salva (pontinho no ícone).
  final ValueListenable<bool>? pendente;

  const AppDestino({
    required this.titulo,
    required this.icone,
    required this.builder,
    this.contador,
    this.papeisPermitidos,
    this.modulos,
    this.soComChefe = false,
    this.atalho,
    this.pendente,
  });

  String? get rotuloAtalho => atalho?.keyLabel;

  bool visivelPara(String? papel, ModuloProvider moduloProvider) =>
      (papeisPermitidos == null || papeisPermitidos!.contains(papel)) &&
      (modulos == null || moduloProvider.algumAtivo(modulos!));

  Widget construirIcone(BuildContext context, {Color? color}) {
    final n = contador?.call(context) ?? 0;
    final icone_ = Icon(icone, color: color);
    final comContagem = n <= 0 ? icone_ : Badge(label: Text(n > 99 ? '99+' : '$n'), child: icone_);
    if (pendente == null) return comContagem;
    return ValueListenableBuilder<bool>(
      valueListenable: pendente!,
      builder: (context, temPendencia, child) => temPendencia
          ? Badge(
              smallSize: 9,
              alignment: AlignmentDirectional.bottomEnd,
              backgroundColor: Theme.of(context).colorScheme.tertiary,
              child: child,
            )
          : child!,
      child: comContagem,
    );
  }
}

final List<AppDestino> appDestinos = [
  AppDestino(titulo: 'Início', icone: Icons.home_outlined, builder: (_) => const InicioScreen()),
  AppDestino(
    titulo: 'Notificações',
    icone: Icons.notifications_outlined,
    builder: (_) => const NotificacoesScreen(),
    contador: (context) => context.watch<NotificacaoProvider>().totalNaoLidas,
  ),
  AppDestino(
    titulo: 'Chefe de gabinete',
    icone: Icons.assignment_outlined,
    builder: (_) => const ChefeGabineteScreen(),
    papeisPermitidos: ['dono', 'gerente'],
    soComChefe: true,
  ),
  AppDestino(
    titulo: 'Vender',
    icone: Icons.shopping_cart_outlined,
    builder: (_) => VendasScreen(),
    atalho: LogicalKeyboardKey.f2,
  ),
  AppDestino(
    titulo: 'Pedidos',
    icone: Icons.pets,
    builder: (_) => const FilaPedidosScreen(),
    contador: (context) => context.watch<HistoricoVendasProvider>().pedidosAtivos.length,
    atalho: LogicalKeyboardKey.f3,
  ),
  AppDestino(
    titulo: 'Planejamento',
    icone: Icons.event_note_outlined,
    builder: (_) => const PlanejamentoScreen(),
    contador: (context) => context.watch<TarefaProvider>().tarefasPendentesHoje.length,
    modulos: [Modulos.planejamento],
  ),
  AppDestino(
    titulo: 'Redes Sociais',
    icone: Icons.photo_camera_outlined,
    builder: (_) => const RedesSociaisScreen(),
    papeisPermitidos: ['dono', 'gerente'],
    modulos: [Modulos.conteudoSocial],
  ),
  AppDestino(
    titulo: 'Entregas',
    icone: Icons.two_wheeler,
    builder: (_) => const PainelEntregasScreen(),
    modulos: [Modulos.entregas],
  ),
  AppDestino(
    titulo: 'Produtos',
    icone: Icons.local_mall,
    builder: (_) => ProdutosScreen(),
    atalho: LogicalKeyboardKey.f4,
    pendente: produtosAlteracaoPendente,
    contador: (context) =>
        context.watch<ProdutoProvider>().produtos.where(_produtoComEstoqueBaixo).length,
  ),
  AppDestino(titulo: 'Kits', icone: Icons.card_giftcard, builder: (_) => const KitsScreen()),
  AppDestino(titulo: 'Histórico', icone: Icons.history, builder: (_) => const HistoricoVendasScreen()),
  // Desempenho e Clientes: hubs que agrupam telas que antes ficavam soltas
  // aqui (Meu Desempenho/Desempenho da Equipe/Estatísticas/Avaliações, e
  // Clientes/Campanhas/Vínculos/Sugestões) — sem restrição de papel no
  // destino em si porque o primeiro item de cada hub (Meu Desempenho,
  // Clientes) é visível pra todo mundo; os demais itens dentro de cada
  // hub continuam exigindo dono/gerente, como já exigiam soltos aqui.
  AppDestino(titulo: 'Desempenho', icone: Icons.insights_outlined, builder: (_) => const DesempenhoHubScreen()),
  AppDestino(titulo: 'Clientes', icone: Icons.person, builder: (_) => const ClientesHubScreen()),
  AppDestino(
    titulo: 'Finanças',
    icone: Icons.money,
    builder: (_) => const FinancasScreen(),
    papeisPermitidos: ['dono', 'gerente'],
  ),
  AppDestino(
    titulo: 'Usuários',
    icone: Icons.person_pin,
    builder: (_) => const UsuariosScreen(),
    papeisPermitidos: ['dono'],
  ),
  AppDestino(
    titulo: 'Configurações',
    icone: Icons.settings,
    builder: (_) => const ConfiguracoesScreen(),
    papeisPermitidos: ['dono', 'gerente'],
  ),
];

/// Lista de destinos já filtrada pro papel do usuário e pelos módulos
/// instalados na loja — usar esta em vez de `appDestinos` diretamente em
/// qualquer shell de navegação.
List<AppDestino> destinosVisiveis(String? papel, ModuloProvider moduloProvider, {required bool temChefe}) =>
    appDestinos.where((d) => (!d.soComChefe || temChefe) && d.visivelPara(papel, moduloProvider)).toList();
