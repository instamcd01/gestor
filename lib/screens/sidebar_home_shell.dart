import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import '../providers/branding_provider.dart';
import '../providers/modulo_provider.dart';
import '../providers/preferencias_provider.dart';
import '../providers/notificacao_provider.dart';
import '../utils/app_destinos.dart';
import 'drawer_home_shell.dart';
import 'meu_perfil_screen.dart';

/// Shell de navegação por barra lateral fixa — layout do modelo "Moderno".
/// Em telas estreitas (celular, < 600dp) cai pro mesmo conteúdo do
/// DrawerHomeShell — um NavigationRail permanente não cabe direito num
/// celular — A MENOS que o usuário tenha ligado a preferência "barra lateral
/// sempre visível" (Configurações > Aparência), aí a barra (só ícones) fica
/// fixa em qualquer largura, ver `PreferenciasProvider.barraLateralFixa`.
/// Acima de 600dp (tablet/desktop — o app também roda no Windows), sempre
/// mostra a barra lateral de verdade, extended (com texto) só a partir de
/// 900dp — a menos que a preferência force o modo ícone-só sempre.
///
/// A barra fica sempre visível enquanto o usuário navega entre os destinos
/// de nível 1 (Início, Vender, Pedidos, ...), via `IndexedStack` — isso
/// mantém o estado de cada seção (busca, rolagem) ao ir e voltar entre elas.
/// Uma tela de detalhe/cadastro empurrada por cima (ex: editar produto) cobre
/// a tela toda, barra incluída, como qualquer outra rota do app — não é um
/// caso especial tratado aqui.
class SidebarHomeShell extends StatefulWidget {
  const SidebarHomeShell({super.key});

  @override
  State<SidebarHomeShell> createState() => _SidebarHomeShellState();
}

class _SidebarHomeShellState extends State<SidebarHomeShell> {
  // Pelo título, não pela posição: a lista muda quando os módulos da loja
  // terminam de carregar (ou o dono instala um), e um índice guardado
  // passaria a apontar pra outro destino.
  String? _tituloSelecionado;

  /// Destinos visíveis no último build — usados pelo atalho de teclado.
  List<AppDestino> _destinos = const [];
  bool _barraVisivel = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_atalho);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<PreferenciasProvider>().carregar();
    });
  }

  bool _irParaSecao(String titulo) {
    if (!mounted || !_barraVisivel) return false;
    final destino = _destinos.where((d) => d.titulo == titulo).firstOrNull;
    if (destino == null) return false;
    _irPara(destino);
    return true;
  }

  @override
  void dispose() {
    if (irParaSecaoDoMenu == _irParaSecao) irParaSecaoDoMenu = null;
    HardwareKeyboard.instance.removeHandler(_atalho);
    super.dispose();
  }

  /// F2 Vender, F3 Pedidos, F4 Produtos (ver `AppDestino.atalho`). Ouvinte
  /// global porque campo de texto em foco seguraria a tecla; só vale com a
  /// barra lateral na tela e nada aberto por cima (diálogo, tela de edição).
  bool _atalho(KeyEvent evento) {
    if (evento is! KeyDownEvent || !_barraVisivel) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final destino = _destinos.where((d) => d.atalho == evento.logicalKey).firstOrNull;
    if (destino == null) return false;
    _irPara(destino);
    return true;
  }

  void _irPara(AppDestino destino) {
    final atual = _destinos.where((d) => d.titulo == _tituloSelecionado).firstOrNull ??
        (_destinos.isEmpty ? null : _destinos.first);
    if (atual == null || atual.titulo == destino.titulo) return;
    // Nada se perde (a tela fica guardada por trás), mas é fácil esquecer.
    final pendente = atual.pendente?.value == true;
    // Tira o cursor do campo da tela que vai ficar escondida: senão o que
    // se digita na tela nova ia parar, sem ninguém ver, naquele campo.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tituloSelecionado = destino.titulo);
    if (pendente) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${atual.titulo} tem alterações não salvas — continuam lá quando você voltar.'),
        ));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final barraSempreFixa = context.watch<PreferenciasProvider>().barraLateralFixa;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 600 && !barraSempreFixa) {
          _barraVisivel = false;
          if (irParaSecaoDoMenu == _irParaSecao) irParaSecaoDoMenu = null;
          return const DrawerHomeShell();
        }
        _barraVisivel = true;
        irParaSecaoDoMenu = _irParaSecao;
        final extended = !barraSempreFixa && constraints.maxWidth >= 900;
        return _buildLayoutLargo(context, extended: extended);
      },
    );
  }

  Widget _buildLayoutLargo(BuildContext context, {required bool extended}) {
    final colorScheme = Theme.of(context).colorScheme;
    final marca = context.watch<BrandingProvider>().marcaPara('app_sidebar');
    final destinos = destinosVisiveis(context.watch<AuthProvider>().papel, context.watch<ModuloProvider>(),
              temChefe: context.select<NotificacaoProvider, bool>((p) => p.temChefe));
    // Defensivo: se o destino selecionado sumiu (papel mudou, módulo
    // desinstalado), volta pro primeiro em vez de estourar.
    final indiceAtual = destinos.indexWhere((d) => d.titulo == _tituloSelecionado);
    final indiceSeguro = indiceAtual >= 0 ? indiceAtual : 0;
    _destinos = destinos;

    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            extended: extended,
            selectedIndex: indiceSeguro,
            // Sem isso, o NavigationRail NÃO rola quando a lista de destinos
            // não cabe na altura da tela (padrão do Flutter é false) — em
            // celular com tela mais baixa, com 12 destinos + avatar fixo no
            // rodapé, isso estourava (RenderFlex overflow).
            scrollable: true,
            // Centralizado (em vez do padrão -1.0 = topo) porque a lista de
            // destinos raramente ocupa a altura toda da tela — alinhado ao
            // topo, sobrava uma faixa vazia grande embaixo que parecia bug.
            groupAlignment: 0.0,
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: switch (marca) {
                null => const SizedBox(height: 32),
                // Padrão INARI: raposa + nome com a barra aberta; só a raposa
                // com ela recolhida (não cabe o nome). Letras grafite no tema
                // claro, brancas no escuro.
                MarcaExibicao(padrao: true) => extended
                    ? Image.asset(
                        Theme.of(context).brightness == Brightness.dark
                            ? 'lib/assets/images/inari_horizontal_claro.png'
                            : 'lib/assets/images/inari_horizontal_escuro.png',
                        height: 40,
                        fit: BoxFit.contain,
                      )
                    : Image.asset('lib/assets/images/inari_raposa.png', height: 32, fit: BoxFit.contain),
                _ => _logoOuIcone(marca.url, colorScheme, tamanho: 32),
              },
            ),
            // Fixo no rodapé (independente do groupAlignment acima) — usa o
            // espaço que sobraria vazio pra algo útil (conta/sair) em vez de
            // só decoração.
            trailing: _rodapeConta(context),
            trailingAtBottom: true,
            onDestinationSelected: (index) => _irPara(destinos[index]),
            destinations: destinos
                .map((destino) => NavigationRailDestination(
                      icon: destino.construirIcone(context),
                      label: destino.rotuloAtalho == null
                          ? Text(destino.titulo)
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(destino.titulo),
                                const SizedBox(width: 10),
                                Text(destino.rotuloAtalho!,
                                    style: TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant)),
                              ],
                            ),
                      // Espaçamento extra entre os ícones — sem isso ficavam
                      // muito colados um no outro, mesmo depois de centralizar
                      // o grupo (groupAlignment acima).
                      padding: const EdgeInsets.symmetric(vertical: 8),
                    ))
                .toList(),
          ),
          const VerticalDivider(width: 1, thickness: 1),
          Expanded(
            child: IndexedStack(
              index: indiceSeguro,
              children: [
                // TickerMode: as seções guardadas por trás ficam "pausadas"
                // (animações e atalhos de teclado delas param de valer).
                for (final (i, destino) in destinos.indexed)
                  TickerMode(
                    key: ValueKey(destino.titulo),
                    enabled: i == indiceSeguro,
                    child: destino.builder(context),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _rodapeConta(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final email = context.watch<AuthProvider>().usuarioAtual?.email ?? '';
    final inicial = email.isNotEmpty ? email[0].toUpperCase() : '?';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: PopupMenuButton<String>(
        tooltip: email.isEmpty ? 'Conta' : email,
        onSelected: (valor) {
          if (valor == 'sair') {
            _confirmarSaida(context);
          } else if (valor == 'perfil') {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const MeuPerfilScreen()));
          }
        },
        itemBuilder: (context) => [
          if (email.isNotEmpty)
            PopupMenuItem<String>(
              enabled: false,
              child: Text(email, style: Theme.of(context).textTheme.bodySmall),
            ),
          const PopupMenuItem<String>(
            value: 'perfil',
            child: Row(children: [Icon(Icons.person_outline, size: 18), SizedBox(width: 8), Text('Meu Perfil')]),
          ),
          const PopupMenuItem<String>(
            value: 'sair',
            child: Row(children: [Icon(Icons.logout, size: 18), SizedBox(width: 8), Text('Sair')]),
          ),
        ],
        child: CircleAvatar(
          radius: 18,
          backgroundColor: colorScheme.primaryContainer,
          child: Text(inicial, style: TextStyle(color: colorScheme.onPrimaryContainer, fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }

  Future<void> _confirmarSaida(BuildContext context) async {
    final confirmou = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sair'),
        content: const Text('Tem certeza que deseja sair da sua conta?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sair'),
          ),
        ],
      ),
    );
    if (confirmou == true && context.mounted) context.read<AuthProvider>().sair();
  }

  // `contain` (não `cover`) + só altura fixa — mesma correção de
  // `drawer_home_shell.dart` (logo raramente é quadrada, `cover` cortava
  // as bordas de qualquer imagem mais larga que alta).
  Widget _logoOuIcone(String? logoUrl, ColorScheme colorScheme, {required double tamanho}) {
    if (logoUrl == null || logoUrl.isEmpty) {
      return Icon(Icons.pets, size: tamanho, color: colorScheme.primary);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: tamanho * 3),
      child: CachedNetworkImage(
        imageUrl: logoUrl,
        height: tamanho,
        fit: BoxFit.contain,
        errorWidget: (context, url, error) => Icon(Icons.pets, size: tamanho, color: colorScheme.primary),
      ),
    );
  }
}
