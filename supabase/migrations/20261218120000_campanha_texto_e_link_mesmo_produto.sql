-- Campanha que cita o produto (fim de ano / Natal 1º toque): o texto citava o produto do ÚLTIMO
-- pedido e os links do site vinham do produto PREVISTO pra acabar (produtos_pendentes_ref) — em
-- 13 dos 43 contatos do fim de ano eram produtos diferentes (achado 18/12).
-- Agora texto, links e estoque saem da MESMA lista de produtos:
--   1) produtos previstos pra acabar (produtos_pendentes_ref) que têm estoque — é o motivo do
--      contato estar na campanha ("pela nossa conta, deve acabar nessa época");
--   2) senão: o item principal do último pedido (com estoque primeiro), regra de antes.
-- Base: versão no ar em 18/12 (com estoque_ultimo_produto e publico_parado_dias).
create or replace function public._campanha_produtos_citados(p_cliente_id uuid, p_ref jsonb, p_empresa_id uuid)
 returns table(id uuid, nome text, estoque integer)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  return query
  select x.id, x.nome, x.est from (
    select pr.id, public._nome_produto_mensagem(pr.nome) as nome, pr.nome as ordem,
      greatest((select coalesce(sum(e.quantidade_atual - coalesce(e.quantidade_reservada, 0)), 0)
                  from estoque e where e.produto_id = pr.id), 0)::integer as est
    from produtos pr
    where jsonb_typeof(p_ref) = 'object'
      and pr.id::text in (select jsonb_object_keys(p_ref))
      and pr.empresa_id = p_empresa_id and pr.ativo and pr.deleted_at is null
  ) x
  where x.est > 0
  order by x.ordem;
  if found then return; end if;

  if p_cliente_id is null then return; end if;
  return query
  select pr.id, public._nome_produto_mensagem(pr.nome), x.est
  from (select p.id from pedidos p
         where p.cliente_id in (select c.id from clientes c where c.id = pessoa_canonica_id(p_cliente_id) or c.pessoa_id = pessoa_canonica_id(p_cliente_id))
           and p.deleted_at is null
           and coalesce(p.status, '') not in ('cancelado', 'aguardando_pagamento')
         order by p.created_at desc limit 1) ult
  join itens_pedido ip on ip.pedido_id = ult.id
  join produtos pr on pr.id = ip.produto_id
  cross join lateral (
    select case when pr.ativo and pr.deleted_at is null then
      greatest((select coalesce(sum(e.quantidade_atual - coalesce(e.quantidade_reservada, 0)), 0)
                  from estoque e where e.produto_id = pr.id), 0)::integer else 0 end as est) x
  order by (x.est > 0) desc, ip.subtotal desc nulls last
  limit 1;
end;
$function$;

revoke all on function public._campanha_produtos_citados(uuid, jsonb, uuid) from public, anon;

create or replace function public.listar_contatos_campanha(p_campanha_id uuid)
 returns table(contato_id uuid, telefone text, nome_whatsapp text, origem text, enviado_em timestamp with time zone, valor_referencia numeric, perfil text, mensagem_personalizada text, produtos_pendentes text[], cliente_id uuid, nome_cliente text, ativou boolean, qtd_pedidos bigint, valor_gasto numeric, tem_carrinho_abandonado boolean, tem_favorito_sem_compra boolean, produtos_links jsonb, estoque_ultimo_produto integer)
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_empresa_id uuid;
  v_cita_ultimo boolean;
  v_menor_primeiro boolean;
  v_parado_dias integer;
begin
  select ca.empresa_id, coalesce('produto_ultimo_pedido' = any(ca.modelo_variaveis), false),
         coalesce(ca.origem_sistema in ('natal_estoque', 'natal_presente'), false), ca.publico_parado_dias
    into v_empresa_id, v_cita_ultimo, v_menor_primeiro, v_parado_dias
    from campanhas_ativacao ca where ca.id = p_campanha_id;
  if v_empresa_id is null or v_empresa_id <> get_empresa_id() then
    raise exception 'Campanha não encontrada';
  end if;

  return query
  select
    cc.id, cc.telefone, cc.nome_whatsapp, cc.origem, cc.enviado_em, cc.valor_referencia, cc.perfil,
    cc.mensagem_personalizada,
    case when v_cita_ultimo then up.nomes else cc.produtos_pendentes end,
    cl.cliente_id, cl.nome_cliente, cl.ativou,
    coalesce(p.qtd_pedidos, 0), coalesce(p.valor_gasto, 0),
    coalesce(cl.ativou, false) and coalesce(p.qtd_pedidos, 0) = 0 and exists (
      select 1 from carrinho ca where ca.cliente_id = cl.cliente_id and ca.status = 'ativo' and ca.valor_total > 0),
    coalesce(cl.ativou, false) and coalesce(p.qtd_pedidos, 0) = 0 and exists (
      select 1 from favoritos f where f.cliente_id = cl.cliente_id),
    case when v_cita_ultimo then up.links else lk.produtos_links end,
    up.estoque
  from campanha_contatos cc
  left join lateral (
    select c.id as cliente_id, c.nome::text as nome_cliente, c.auth_user_id is not null as ativou
    from clientes c
    where c.id = cc.cliente_id and c.empresa_id = v_empresa_id and c.deleted_at is null
  ) cl0 on true
  left join lateral (
    select c.id as cliente_id, c.nome::text as nome_cliente, c.auth_user_id is not null as ativou
    from clientes c
    where cl0.cliente_id is null and c.empresa_id = v_empresa_id and c.deleted_at is null
      and (right(regexp_replace(c.telefone, '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11)
        or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11))
    order by (c.auth_user_id is not null) desc, c.created_at desc
    limit 1
  ) clt on true
  cross join lateral (
    select coalesce(cl0.cliente_id, clt.cliente_id) as cliente_id,
      case when cl0.cliente_id is not null then cl0.nome_cliente else clt.nome_cliente end as nome_cliente,
      coalesce(cl0.ativou, clt.ativou) as ativou
  ) cl
  -- Texto, links e estoque do MESMO produto (ver comentário do topo).
  left join lateral (
    select array_agg(pc.nome) as nomes,
           jsonb_agg(jsonb_build_object('id', pc.id, 'rotulo', coalesce(nullif(trim(pr.nome_comercial), ''), pr.nome))) as links,
           min(pc.estoque) as estoque
    from public._campanha_produtos_citados(cl.cliente_id, cc.produtos_pendentes_ref, v_empresa_id) pc
    join produtos pr on pr.id = pc.id
    where v_cita_ultimo
    having count(*) > 0
  ) up on true
  left join lateral (
    select count(*) as qtd_pedidos, coalesce(sum(valor_total), 0) as valor_gasto
    from pedidos
    where pedidos.cliente_id = cl.cliente_id and pedidos.empresa_id = v_empresa_id
      and pedidos.status <> 'cancelado'
      and pedidos.created_at between cc.enviado_em and cc.enviado_em + interval '14 days'
  ) p on cl.cliente_id is not null and cc.enviado_em is not null
  left join lateral (
    select jsonb_agg(
      jsonb_build_object('id', pr.id, 'rotulo', coalesce(nullif(trim(pr.nome_comercial), ''), pr.nome))
      order by array_position(cc.produtos_pendentes, pr.nome) nulls last
    ) as produtos_links
    from produtos pr
    where not v_cita_ultimo
      and jsonb_typeof(cc.produtos_pendentes_ref) = 'object'
      and pr.id::text in (select jsonb_object_keys(cc.produtos_pendentes_ref))
      and pr.empresa_id = v_empresa_id
  ) lk on true
  where cc.campanha_id = p_campanha_id
    and cc.recomprado_em is null
    and not cc.grupo_controle
    and (not v_cita_ultimo or up.nomes is not null or cc.enviado_em is not null)
    and (v_parado_dias is null or cc.enviado_em is not null
         or not public._campanha_comprou_recente(v_empresa_id, cl.cliente_id, cc.telefone, v_parado_dias))
  order by case when v_menor_primeiro then -cc.prioridade_ordenacao else cc.prioridade_ordenacao end desc nulls last,
    cc.criado_em desc;
end;
$function$;
