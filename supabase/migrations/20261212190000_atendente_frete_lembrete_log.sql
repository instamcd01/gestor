-- 12/12 (Lucas: "pode fazer todos"): pacote de melhorias da atendente, aplicado no banco por MCP.
-- Os patches em funções grandes foram feitos com replace() no texto da função; os originais estão em
-- _backup_funcoes: whatsapp_atendente_frete_12_12_antes, _atendente_lembrete_12_12_antes,
-- _atendente_vendas_perdidas_12_12_antes, whatsapp_atendente_preparar_12_12_antes.
--
-- (1) Frete: sem retirada na loja. whatsapp_atendente_frete devolve sugestao_frete_gratis + instrucao_frete quando
--     falta até R$ 80 pro grátis: 1 item (o que o cliente já comprou, senão um mais vendido de ração/areia/petisco/sachê/tapete)
--     com preço >= o que falta. Função nova abaixo (_atendente_completar_frete).
-- (2) _atendente_lembrete: não oferece de novo produto já oferecido na conversa nas últimas 12 h (Dilza: Pet Delícia 2x).
-- (3) _atendente_vendas_perdidas: receita/produto só em foto entra no relatório (Romina ficava de fora).
-- (4) whatsapp_atendente_preparar: botão ("Chegou certinho") e reação não cancelam a resposta a um texto anterior (Helen).
--     No n8n wf03, "Resumo do pedido" também não conta 'button' como cliente_mandou_mais.
-- (5) atendente_log: rastro por resposta pra auditoria ('regras' do nó Montar instruções e 'busca' com a lista enviada,
--     gravado pelo nó "Buscar produto" do wf GwgVLThgx5sc1gNO via CTE).

create or replace function public._atendente_completar_frete(p_empresa uuid, p_falta numeric, p_mensagem_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_cli uuid; v_r jsonb;
begin
  if p_falta is null or p_falta <= 0 or p_falta > 80 then return null; end if;
  select cv.cliente_id into v_cli from mensagens m join conversas cv on cv.id = m.conversa_id where m.id = p_mensagem_id;
  with base as (
    select pr.id, pr.nome, coalesce(pr.preco_promocional, pr.preco) preco,
           (select count(*) from itens_pedido ip join pedidos pe on pe.id = ip.pedido_id
             where ip.produto_id = pr.id and pe.cliente_id = v_cli and pe.status <> 'cancelado') do_cliente,
           (select coalesce(sum(ip.quantidade), 0) from itens_pedido ip join pedidos pe on pe.id = ip.pedido_id
             where ip.produto_id = pr.id and pe.created_at > now() - interval '60 days' and pe.status <> 'cancelado') vendas
      from produtos pr
     where pr.empresa_id = p_empresa and pr.ativo and pr.deleted_at is null and coalesce(pr.exibir_no_catalogo, true)
       and coalesce(pr.preco_promocional, pr.preco) between p_falta and p_falta + 60
       and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = pr.id), 0) > 0
       and pr.nome ~* '^(ração|areia|petisco|bifinho|snack|sachê|tapete)'
  )
  select jsonb_build_object('nome', _nome_curto(nome), 'preco', preco, 'ja_comprou', do_cliente > 0) into v_r
    from base where do_cliente > 0 or vendas >= 3
   order by (do_cliente > 0) desc, do_cliente desc, vendas desc, preco limit 1;
  return v_r;
end $$;
revoke all on function public._atendente_completar_frete(uuid, numeric, uuid) from public, anon, authenticated;

create table if not exists public.atendente_log (
  id bigint generated always as identity primary key,
  empresa_id uuid, conversa_id uuid, mensagem_id uuid,
  etapa text not null,
  dados jsonb,
  criado_em timestamptz not null default now()
);
create index if not exists atendente_log_conversa_idx on public.atendente_log (conversa_id, criado_em);
alter table public.atendente_log enable row level security;
revoke all on public.atendente_log from anon, authenticated;

create or replace function public.atendente_log_gravar(p_mensagem_id uuid, p_etapa text, p_dados jsonb)
returns void language sql security definer set search_path to 'public' as $$
  insert into atendente_log (empresa_id, conversa_id, mensagem_id, etapa, dados)
  select cv.empresa_id, cv.id, m.id, p_etapa, p_dados from mensagens m join conversas cv on cv.id = m.conversa_id where m.id = p_mensagem_id;
  delete from atendente_log where criado_em < now() - interval '60 days' and random() < 0.01;
$$;
revoke all on function public.atendente_log_gravar(uuid, text, jsonb) from public, anon, authenticated;
