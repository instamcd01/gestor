import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestList, PostgrestTransformBuilder;

import '../config/supabase_config.dart';
import '../models/cliente.dart';
import '../models/pet.dart';
import '../providers/cliente_provider.dart' show canalKyteHistorico;
import '../utils/telefone_utils.dart';

/// Camada de acesso a dados de clientes e seus pets. O isolamento por
/// empresa é garantido pelo RLS — não filtramos empresa_id manualmente
/// nas leituras.
class ClienteRepository {
  static const _selectComPets = '*, pets(*)';

  /// Busca um cliente específico por id, sem os filtros de `listar()`
  /// (inclui histórico Kyte ainda não promovido) — usado como fallback
  /// quando quem chama já sabe o id (ex: retomar um carrinho salvo) e
  /// `ClientProvider.clientes` (a lista filtrada) não encontra, porque o
  /// cliente é um cadastro do histórico Kyte que nunca foi promovido.
  /// Achado real 12/09: dava pra salvar um carrinho pra esse tipo de
  /// cadastro (salvar_carrinho_staff não tem essa restrição), mas não
  /// dava pra reabrir depois — "Cliente não encontrado na lista carregada".
  Future<Cliente?> buscarPorId(String id) async {
    final data = await supabase
        .from('clientes')
        .select(_selectComPets)
        .eq('id', id)
        .isFilter('deleted_at', null)
        .maybeSingle();
    if (data == null) return null;
    return Cliente.fromSupabase(data);
  }

  /// O aviso de status chega sozinho no celular desse cliente? Campo calculado
  /// (`recebe_push`), caro demais pra vir na lista inteira de `listar()`.
  Future<bool> recebePush(String id) async {
    final data = await supabase.from('clientes').select('id, recebe_push').eq('id', id).maybeSingle();
    return data?['recebe_push'] as bool? ?? false;
  }

  /// [empresaId]: a RLS também libera o próprio cadastro de quem é cliente em
  /// outra loja (`clientes_cliente_le_proprio`, é o que o site usa). Sem este
  /// filtro, esse cadastro de fora entrava na lista de clientes do Gestor.
  ///
  /// Em páginas de 1000: o Supabase devolve no máximo 1000 linhas por
  /// consulta. Sem isso, com 5.937 clientes (27/11), quem vinha depois dos
  /// 1000 primeiros em ordem alfabética sumia da busca (achado real 29/11,
  /// "Mariana" era a nº 3.880).
  Future<List<Cliente>> listar({String? empresaId}) async {
    const tamanhoPagina = 1000;
    final linhas = <Map<String, dynamic>>[];
    var inicio = 0;
    while (true) {
      final pagina = await _consultaListar(empresaId).range(inicio, inicio + tamanhoPagina - 1);
      linhas.addAll(List<Map<String, dynamic>>.from(pagina));
      if (pagina.length < tamanhoPagina) break;
      inicio += tamanhoPagina;
    }
    return linhas.map(Cliente.fromSupabase).toList();
  }

  PostgrestTransformBuilder<PostgrestList> _consultaListar(String? empresaId) {
    var consulta = supabase.from('clientes').select(_selectComPets).isFilter('deleted_at', null);
    if (empresaId != null) consulta = consulta.eq('empresa_id', empresaId);
    return consulta
        // Cadastros "consultivos" do histórico do Kyte (sem login, nunca
        // fazem pedido novo) — ficam fora da lista padrão (que alimenta
        // busca de venda/entrega, onde não faz sentido escolher um deles)
        // e têm aba própria em ClientesScreen (ver listarHistoricoKyte).
        //
        // `.neq()` sozinho excluía também quem tem canal_origem NULL — em
        // SQL, `null <> 'kyte_historico'` dá null, não true, então a linha
        // some do resultado. E todo cliente PROMOVIDO do histórico Kyte
        // (promover_cliente_kyte_historico) fica com canal_origem null de
        // propósito — ou seja, isso sumia com todo mundo recém-promovido
        // da lista normal de clientes (achado real 12/09, cliente com 11
        // pedidos reais invisível na busca). `.or()` cobre os dois casos:
        // null OU diferente de 'kyte_historico'.
        .or('canal_origem.is.null,canal_origem.neq.kyte_historico')
        .order('nome', ascending: true)
        // Desempate estável: nome repetido sem isso pode repetir ou sumir
        // entre uma página e outra.
        .order('id', ascending: true);
  }

  /// Só os cadastros "consultivos" do histórico do Kyte (ver
  /// [[gestor_vinculo_cliente_cross_canal]]) — sem login, sem pets,
  /// existem só pra preservar o histórico de pedidos antigo. Separado de
  /// `listar()` porque não devem aparecer em nenhum fluxo de escolher um
  /// cliente pra ação nova (entrega, venda) — só na aba de consulta.
  Future<List<Cliente>> listarHistoricoKyte() async {
    final data = await supabase
        .from('clientes')
        .select(_selectComPets)
        .isFilter('deleted_at', null)
        .eq('canal_origem', 'kyte_historico')
        .order('total_gasto', ascending: false);

    return (data as List)
        .map((row) => Cliente.fromSupabase(row as Map<String, dynamic>))
        .toList();
  }

  Future<Cliente> criar(Cliente cliente, {required String empresaId}) async {
    final clienteInserido = await supabase
        .from('clientes')
        .insert({...cliente.toSupabaseMap(), 'empresa_id': empresaId})
        .select()
        .single();

    final clienteId = clienteInserido['id'] as String;
    final petsInseridos = await _inserirPets(cliente.pets, clienteId);
    await _detectarVinculos(clienteId);

    return Cliente.fromSupabase({...clienteInserido, 'pets': petsInseridos});
  }

  /// Cadastro manual (tela "Adicionar Cliente") não passa pela RPC
  /// `completar_cadastro_cliente` (essa é só do fluxo de login do site), que
  /// é quem hoje dispara a detecção de vínculo pra cadastro novo — sem isso,
  /// digitar aqui o telefone/CPF de alguém que já tem um cadastro "Histórico
  /// Kyte" ou um cadastro antigo sem login criaria mais um duplicado nunca
  /// sugerido pra vínculo. Best-effort: nunca deixa isso quebrar o cadastro
  /// em si (o cliente já foi criado com sucesso nesse ponto).
  Future<void> _detectarVinculos(String clienteId) async {
    try {
      await supabase.rpc('detectar_vinculo_por_telefone_kyte', params: {'p_cliente_id': clienteId});
      await supabase.rpc('detectar_vinculo_por_documento', params: {'p_cliente_id': clienteId});
    } catch (_) {
      // silencioso de propósito — não é crítico pro cadastro ter sido criado.
    }
  }

  /// Converte um cadastro "consultivo" do Histórico Kyte num cliente normal,
  /// pronto pra usar numa venda nova — move `telefone_kyte` pra `telefone` e
  /// limpa `canal_origem`, na mesma linha (nenhum registro novo é criado, o
  /// histórico de pedidos já vinculado a esse `id` continua intacto). A RPC
  /// recusa se já existir outro cadastro real com esse telefone (aí é caso
  /// de vínculo manual, não de promoção direta) — ver
  /// [[gestor_vinculo_cliente_cross_canal]].
  Future<void> promoverHistoricoKyte(String clienteId) async {
    await supabase.rpc('promover_cliente_kyte_historico', params: {'p_cliente_id': clienteId});
  }

  /// Payload do UPDATE genérico de `atualizar()` — separado (e puro) pra
  /// poder ser testado sem banco.
  ///
  /// `saldo` nunca vai (movimentação passa por registrar_movimentacao_saldo).
  ///
  /// Entrar/sair do Histórico Kyte é só pela RPC promover_cliente_kyte_
  /// historico. Quando o objeto ainda diz `kyte_historico` (cadastro não
  /// promovido, OU um objeto desatualizado de antes da promoção — achado
  /// real 26/09, Fabiana), não manda `canal_origem` nem `telefone`: o banco
  /// mantém o que já tem. Isso preserva o desenho do consultivo Kyte
  /// (`telefone` = placeholder único, número real só em `telefone_kyte`,
  /// pra entrar_ou_criar_cliente nunca casar login com ele) e impede que
  /// uma tela velha desfaça uma promoção já feita.
  static Map<String, dynamic> payloadAtualizacao(Cliente cliente) {
    final payload = cliente.toSupabaseMap()..remove('saldo');
    final telefone = (payload['telefone'] as String? ?? '').trim();
    if (payload['canal_origem'] == canalKyteHistorico ||
        RegExp(r'^kyte-sem-numero-\d+$').hasMatch(telefone)) {
      payload.remove('canal_origem');
      payload.remove('telefone');
    }
    return payload;
  }

  Future<void> atualizar(Cliente cliente) async {
    if (cliente.idCliente == null) {
      throw ArgumentError('Cliente sem id não pode ser atualizado');
    }

    // saldo é sempre escrito via registrar_movimentacao_saldo (abaixo) pra
    // manter o extrato completo — não deixamos o update genérico tocar nele.
    final anterior = await supabase
        .from('clientes')
        .select('saldo')
        .eq('id', cliente.idCliente!)
        .single();
    final saldoAnterior = (anterior['saldo'] as num?)?.toDouble() ?? 0.0;

    final payload = payloadAtualizacao(cliente);
    await supabase.from('clientes').update(payload).eq('id', cliente.idCliente!);

    final delta = cliente.saldo - saldoAnterior;
    if (delta.abs() >= 0.01) {
      await supabase.rpc('registrar_movimentacao_saldo', params: {
        'p_cliente_id': cliente.idCliente,
        'p_tipo': delta > 0 ? 'credito' : 'debito',
        'p_valor': delta.abs(),
        'p_motivo': 'Ajuste manual no cadastro do cliente',
      });
    }

    // Estratégia simples e segura pra sincronizar os pets: substitui todos.
    // Como o volume de pets por cliente é pequeno, o custo é desprezível.
    await supabase.from('pets').delete().eq('cliente_id', cliente.idCliente!);
    await _inserirPets(cliente.pets, cliente.idCliente!);
  }

  /// Guarda a distância/tempo de rota real (Google Maps) calculados pro
  /// endereço desse cliente — evita recalcular (chamada paga à API) no
  /// próximo checkout, e alimenta os cards da Fila de Pedidos. `metadata`
  /// é jsonb com outras chaves (observação, interesses etc.) — por isso lê
  /// e faz merge em vez de sobrescrever a coluna inteira.
  Future<void> atualizarDistancia(
    String clienteId, {
    required double rangeDistancia,
    required int estimativaEntrega,
  }) async {
    final atual = await supabase.from('clientes').select('metadata').eq('id', clienteId).single();
    final metadata = Map<String, dynamic>.from((atual['metadata'] as Map<String, dynamic>?) ?? {});
    metadata['rangeDistancia'] = rangeDistancia;
    metadata['estimativaEntrega'] = estimativaEntrega;
    await supabase.from('clientes').update({'metadata': metadata}).eq('id', clienteId);
  }

  /// Desfaz o vínculo de login do cliente (`auth_user_id`) — usado quando
  /// ele perdeu o telefone antigo e não consegue mais receber o SMS de
  /// verificação. Editar `telefone` sozinho não resolve: o login continua
  /// preso à sessão antiga até esse vínculo ser limpo. No próximo login
  /// com o número atualizado, `entrar_ou_criar_cliente` reconecta este
  /// mesmo cadastro (casa por telefone quando `auth_user_id is null`) em
  /// vez de criar um cliente novo do zero. Gatilho `trg_notificar_cliente_
  /// acesso_redefinido` grava a auditoria (quem fez, quando).
  ///
  /// [novoTelefone], se informado, já atualiza o telefone na mesma chamada
  /// (evita a equipe ter que passar por "Editar Dados" antes) — sempre
  /// normalizado via `normalizarTelefoneParaAuth`, porque a RPC de login só
  /// casa por telefone se o valor salvo bater exatamente com o formato que
  /// o Supabase Auth grava no JWT (dígitos + DDI 55, sem máscara) — salvar
  /// com máscara (como o "Editar Dados" comum faz) deixaria essa
  /// redefinição inútil na prática.
  Future<void> redefinirAcesso(String clienteId, {String? novoTelefone}) async {
    final payload = <String, dynamic>{'auth_user_id': null};
    if (novoTelefone != null && novoTelefone.trim().isNotEmpty) {
      payload['telefone'] = normalizarTelefoneParaAuth(novoTelefone);
    }
    await supabase.from('clientes').update(payload).eq('id', clienteId);
  }

  Future<void> excluir(String clienteId) async {
    await supabase
        .from('clientes')
        .update({'deleted_at': DateTime.now().toIso8601String()})
        .eq('id', clienteId);
  }

  Future<List<Map<String, dynamic>>> _inserirPets(List<Pet> pets, String clienteId) async {
    if (pets.isEmpty) return [];

    final payload = pets.map((p) => {...p.toSupabaseMap(), 'cliente_id': clienteId}).toList();
    final inseridos = await supabase.from('pets').insert(payload).select();
    return List<Map<String, dynamic>>.from(inseridos);
  }
}
