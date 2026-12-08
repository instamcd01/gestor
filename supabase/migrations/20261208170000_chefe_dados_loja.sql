-- Chefe de gabinete (gestor-conteudo-social/scripts/chefe): números da loja pro resumo diário.
-- Pedido do Lucas em 08/12/2026. Só leitura e sem dado pessoal de cliente.
-- Acesso por chave própria: aqui fica só o sha256; a chave vive no .env do PC. Cada chave vale pra 1 loja.
-- Pra cortar o acesso: update public.chefe_acesso set ativo = false;

create table if not exists public.chefe_acesso (
  chave_hash text primary key,
  empresa_id uuid not null references public.empresas(id) on delete cascade,
  ativo boolean not null default true,
  ultimo_uso timestamptz,
  criado_em timestamptz not null default now()
);
alter table public.chefe_acesso enable row level security;
revoke all on public.chefe_acesso from public, anon, authenticated;

create or replace function public.chefe_dados_loja(p_chave text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_emp uuid;
  v_uso timestamptz;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_inicio timestamptz := (v_hoje::timestamp at time zone 'America/Sao_Paulo');
  v jsonb;
begin
  select a.empresa_id, a.ultimo_uso into v_emp, v_uso from public.chefe_acesso a
  where a.ativo and a.chave_hash = encode(extensions.digest(coalesce(p_chave, ''), 'sha256'), 'hex');
  if v_emp is null then
    raise exception 'acesso negado' using errcode = '42501';
  end if;

  -- promessa dos termos da INARI: acesso aos dados da loja fica registrado (1 linha por dia)
  if v_uso is null or (v_uso at time zone 'America/Sao_Paulo')::date < v_hoje then
    perform public.registrar_acesso_plataforma(v_emp, 'Chefe de gabinete (robô)', 'Resumo diário pedido pelo dono',
      'Totais de vendas, estoque, compras, despesas, campanhas e posts, sem dados de clientes', 'banco');
  end if;
  update public.chefe_acesso set ultimo_uso = now()
  where chave_hash = encode(extensions.digest(p_chave, 'sha256'), 'hex');

  select jsonb_build_object(
    'lido_em', to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'),
    'ontem', (select to_jsonb(r) from public.resumo_diario_dono_v2(v_emp) r),
    'vendas_por_canal', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.faturamento_7d desc), '[]') from (
        select p.canal_venda as canal,
               count(*) filter (where p.created_at >= v_inicio - interval '7 days') as pedidos_7d,
               coalesce(round(sum(p.valor_total) filter (where p.created_at >= v_inicio - interval '7 days'), 2), 0) as faturamento_7d,
               coalesce(round(sum(p.lucro_bruto) filter (where p.created_at >= v_inicio - interval '7 days'), 2), 0) as lucro_7d,
               coalesce(round(sum(p.valor_total) filter (where p.created_at < v_inicio - interval '7 days'), 2), 0) as faturamento_7d_anteriores,
               coalesce(round(sum(p.lucro_bruto) filter (where p.created_at < v_inicio - interval '7 days'), 2), 0) as lucro_7d_anteriores
        from public.pedidos p
        where p.empresa_id = v_emp and p.deleted_at is null and p.status = 'entregue' and p.canal_venda <> 'kyte_historico'
          and p.created_at >= v_inicio - interval '14 days' and p.created_at < v_inicio
        group by 1) t),
    'hoje_ate_agora', (
      select jsonb_build_object('pedidos', count(*), 'valor', coalesce(sum(p.valor_total), 0))
      from public.pedidos p
      where p.empresa_id = v_emp and p.deleted_at is null and p.status <> 'cancelado' and p.canal_venda <> 'kyte_historico'
        and p.created_at >= v_inicio),
    -- entre os 60 que mais vendem: estoque pra 14 dias ou menos
    'estoque_acabando', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.vendidos_60d desc), '[]') from (
        select pr.nome as produto, e.quantidade_atual as estoque, m.vendidos as vendidos_60d,
               round(greatest(e.quantidade_atual, 0) / (m.vendidos / 60.0), 0) as dias_de_estoque,
               coalesce((select sum(greatest(coalesce(ic.quantidade_confirmada, ic.quantidade_pedida, 0) - coalesce(ic.quantidade_recebida, 0), 0))
                         from public.itens_pedido_compra ic join public.pedidos_compra pc on pc.id = ic.pedido_compra_id
                         where pc.empresa_id = v_emp and pc.status = 'enviado'
                           and coalesce(ic.produto_substituto_id, ic.produto_id) = pr.id), 0) as ja_pedido_ao_fornecedor
        from (select ip.produto_id, sum(ip.quantidade)::numeric as vendidos
              from public.itens_pedido ip join public.pedidos p on p.id = ip.pedido_id
              where p.empresa_id = v_emp and p.deleted_at is null and p.status = 'entregue'
                and p.canal_venda <> 'kyte_historico' and p.created_at >= v_inicio - interval '60 days'
              group by 1 having sum(ip.quantidade) > 0 order by 2 desc limit 60) m
        join public.produtos pr on pr.id = m.produto_id and pr.deleted_at is null and pr.ativo
        join public.estoque e on e.produto_id = pr.id and e.empresa_id = v_emp
        where greatest(e.quantidade_atual, 0) / (m.vendidos / 60.0) <= 14
        order by m.vendidos desc limit 25) t),
    'compras_sem_recebimento', (
      select coalesce(jsonb_agg(jsonb_build_object('pedido', pc.numero_sequencial, 'fornecedor', f.nome, 'valor', pc.valor_total,
               'enviado_ha_dias', v_hoje - (pc.data_envio at time zone 'America/Sao_Paulo')::date) order by pc.data_envio), '[]')
      from public.pedidos_compra pc left join public.fornecedores f on f.id = pc.fornecedor_id
      where pc.empresa_id = v_emp and pc.status = 'enviado'),
    'despesas_vencidas_ou_ate_7_dias', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.vence), '[]') from (
        select d.descricao, d.valor, d.data_vencimento as vence, d.data_vencimento < v_hoje as vencida
        from public.despesas d
        where d.empresa_id = v_emp and d.deleted_at is null and d.status = 'pendente' and d.data_vencimento <= v_hoje + 7
        order by d.data_vencimento desc limit 30) t),
    'campanhas', (
      select coalesce(jsonb_agg(to_jsonb(t)), '[]') from (
        select c.nome, c.modelo_whatsapp as modelo,
               c.envio_automatico, count(k.id) as contatos,
               count(k.enviado_em) as enviados,
               count(*) filter (where k.enviado_em >= v_inicio) as enviados_hoje,
               count(*) filter (where k.grupo_controle) as sem_mensagem_pra_comparar,
               count(k.recomprado_em) as voltaram_a_comprar,
               count(*) filter (where k.envio_auto_erro is not null) as com_erro
        from public.campanhas_ativacao c left join public.campanha_contatos k on k.campanha_id = c.id
        where c.empresa_id = v_emp and c.deleted_at is null and (c.criado_em > now() - interval '30 days' or c.envio_automatico)
        group by c.id order by c.criado_em desc limit 12) t),
    'posts', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.quando), '[]') from (
        select po.titulo, po.canal, po.status, to_char(po.agendado_para at time zone 'America/Sao_Paulo', 'MM-DD HH24:MI') as quando, left(po.erro, 160) as erro
        from public.posts_conteudo po
        where po.empresa_id = v_emp and po.agendado_para >= v_inicio - interval '1 day' and po.agendado_para < v_inicio + interval '2 days') t),
    'sistema_com_problema', (
      select coalesce(jsonb_agg(jsonb_build_object('item', t.item, 'detalhe', left(t.detalhe, 200))), '[]')
      from (select distinct on (c.item) c.item, c.ok, c.detalhe from public.checkup_sistema c
            where c.executado_em > now() - interval '26 hours' order by c.item, c.executado_em desc) t
      where not t.ok and (select e.recebe_alertas_sistema from public.empresas e where e.id = v_emp))
  ) into v;
  return v;
end;
$function$;

revoke all on function public.chefe_dados_loja(text) from public, authenticated;
grant execute on function public.chefe_dados_loja(text) to anon;
