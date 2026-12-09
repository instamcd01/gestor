import 'widgets/aviso_nova_versao.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'widgets/chefe_flutuante.dart';
import 'package:flutter/rendering.dart' show SemanticsBinding;
import 'package:gestor/providers/carrinho_provider.dart';
import 'package:gestor/providers/historico_vendas_provider.dart';
import 'package:gestor/screens/historico_vendas_screen.dart';
import 'package:gestor/screens/fila_pedidos_screen.dart';
import 'package:provider/provider.dart';
import 'screens/home_screen.dart';
import 'providers/produto_provider.dart';
import 'providers/kit_produto_provider.dart';
import 'providers/cliente_provider.dart';
import 'providers/branding_provider.dart';
import 'providers/auth_provider.dart';
import 'providers/usuario_provider.dart';
import 'providers/zona_entrega_provider.dart';
import 'providers/zona_entrega_99food_provider.dart';
import 'providers/fornecedor_provider.dart';
import 'providers/despesa_provider.dart';
import 'providers/preferencias_provider.dart';
import 'providers/notificacao_provider.dart';
import 'providers/entrada_provider.dart';
import 'providers/cupom_provider.dart';
import 'providers/pedido_compra_provider.dart';
import 'providers/banner_home_provider.dart';
import 'providers/entregador_provider.dart';
import 'providers/tarefa_provider.dart';
import 'providers/sugestao_planejamento_provider.dart';
import 'providers/meta_financeira_provider.dart';
import 'providers/modulo_provider.dart';
import 'providers/metodos_pagamento_provider.dart';
import 'screens/auth_gate.dart';
import 'config/supabase_config.dart';
import 'services/navegacao_notificacao.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Web com ?semantica=1: liga a árvore de acessibilidade desde o início
  // (leitores de tela e gravação automatizada dos vídeos de homologação).
  if (kIsWeb && Uri.base.queryParameters['semantica'] == '1') {
    SemanticsBinding.instance.ensureSemantics();
  }

  // Backend único do app (auth, dados multi-tenant com RLS, storage).
  await SupabaseConfig.inicializar();

  // Carrega a cor/tema/layout do último branding salvo NESTE aparelho antes
  // do primeiro frame — sem isso, o app sempre nascia com a cor padrão e só
  // trocava pra cor real da empresa depois que `carregarBranding` (que
  // depende de autenticação + rede) terminava, um "flash" visível toda vez.
  final brandingProvider = BrandingProvider();
  await brandingProvider.carregarCachePrevio();

  runApp(MyApp(brandingProvider: brandingProvider));
}

class MyApp extends StatelessWidget {
  final BrandingProvider brandingProvider;

  const MyApp({super.key, required this.brandingProvider});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [

        ChangeNotifierProvider(create: (_) => ProdutoProvider()),
        ChangeNotifierProvider(create: (_) => KitProdutoProvider()),
        ChangeNotifierProvider(create: (_) => ClientProvider()),
        ChangeNotifierProvider(create: (_) => HistoricoVendasProvider()),
        ChangeNotifierProvider(create: (_) => CarrinhoProvider()),
        ChangeNotifierProvider.value(value: brandingProvider),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => UsuarioProvider()),
        ChangeNotifierProvider(create: (_) => ZonaEntregaProvider()),
        ChangeNotifierProvider(create: (_) => ZonaEntrega99FoodProvider()),
        ChangeNotifierProvider(create: (_) => FornecedorProvider()),
        ChangeNotifierProvider(create: (_) => DespesaProvider()),
        ChangeNotifierProvider(create: (_) => PreferenciasProvider()),
        ChangeNotifierProvider(create: (_) => NotificacaoProvider()),
        ChangeNotifierProvider(create: (_) => EntradaProvider()),
        ChangeNotifierProvider(create: (_) => CupomProvider()),
        ChangeNotifierProvider(create: (_) => PedidoCompraProvider()),
        ChangeNotifierProvider(create: (_) => BannerHomeProvider()),
        ChangeNotifierProvider(create: (_) => EntregadorProvider()),
        ChangeNotifierProvider(create: (_) => TarefaProvider()),
        ChangeNotifierProvider(create: (_) => SugestaoPlanejamentoProvider()),
        ChangeNotifierProvider(create: (_) => MetaFinanceiraProvider()),
        ChangeNotifierProvider(create: (_) => ModuloProvider()),
        ChangeNotifierProvider(create: (_) => MetodosPagamentoProvider()),
      ],
      child: Consumer<BrandingProvider>(
        builder: (context, branding, _) {
          return MaterialApp(
            navigatorKey: navigatorKey,
            title: 'INARI',
            theme: branding.temaClaro,
            darkTheme: branding.temaEscuro,
            themeMode: branding.temaModo,
            home: const AuthGate(),
            builder: (context, child) => AvisoNovaVersao(child: ChefeFlutuante(child: child ?? const SizedBox.shrink())),
            routes: {
              '/home': (context) => HomeScreen(),
              '/historico_vendas': (context) => HistoricoVendasScreen(),
              '/pedidos': (context) => const FilaPedidosScreen(),
            },
          );
        },
      ),
    );
  }
}

