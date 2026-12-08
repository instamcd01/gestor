-- Envio manual de campanha que cita o produto do último pedido (Natal 1º toque): a lista passa a
-- devolver esse produto em produtos_pendentes (mesma regra do envio oficial: item principal do último
-- pedido, com estoque) e esconde quem ainda não recebeu e está sem o produto em estoque.
-- Nas campanhas de Natal a prioridade 1 é a melhor (igual ao envio oficial); nas outras segue a maior primeiro.
create or replace function public.listar_contatos_campanha(p_campanha_id uuid)
 returns table(contato_id uuid, telefone text, nome_whatsapp text, origem text, enviado_em timestamp with time zone, valor_referencia numeric, perfil text, mensagem_personalizada text, produtos_pendentes text[], cliente_id uuid, nome_cliente text, ativou boolean, qtd_pedidos bigint, valor_gasto numeric, tem_carrinho_abandonado boolean, tem_favorito_sem_compra boolean, produtos_links jsonb)
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_empresa_id uuid;
  v_cita_ultimo boolean;
  v_menor_primeiro boolean;
begin
  select ca.empresa_id, coalesce('produto_ultimo_pedido' = any(ca.modelo_variaveis), false),
         coalesce(ca.origem_sistema in ('natal_estoque', 'natal_presente'), false)
    into v_empresa_id, v_cita_ultimo, v_menor_primeiro
    from campanhas_ativacao ca where ca.id = p_campanha_id;
  if v_empresa_id is null or v_empresa_id <> get_empresa_id() then
    raise exception 'Campanha não encontrada';
  end if;

  return query
  select
    cc.id, cc.telefone, cc.nome_whatsapp, cc.origem, cc.enviado_em, cc.valor_referencia, cc.perfil,
    cc.mensagem_personalizada,
    case when v_cita_ultimo then case when up.produto is not null then array[up.produto] end
         else cc.produtos_pendentes end,
    cl.cliente_id, cl.nome_cliente, cl.ativou,
    coalesce(p.qtd_pedidos, 0), coalesce(p.valor_gasto, 0),
    coalesce(cl.ativou, false) and coalesce(p.qtd_pedidos, 0) = 0 and exists (
      select 1 from carrinho ca where ca.cliente_id = cl.cliente_id and ca.status = 'ativo' and ca.valor_total > 0),
    coalesce(cl.ativou, false) and coalesce(p.qtd_pedidos, 0) = 0 and exists (
      select 1 from favoritos f where f.cliente_id = cl.cliente_id),
    lk.produtos_links
  from campanha_contatos cc
  left join lateral (
    select c.id as cliente_id, c.nome::text as nome_cliente, c.auth_user_id is not null as ativou
    from clientes c
    where c.empresa_id = v_empresa_id and c.deleted_at is null
      and (c.id = cc.cliente_id
        or right(regexp_replace(c.telefone, '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11)
        or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11))
    order by (c.id = cc.cliente_id) desc, (c.auth_user_id is not null) desc, c.created_at desc
    limit 1
  ) cl on true
  left join lateral (
    select case when v_cita_ultimo then public._campanha_produto_ultimo_pedido(cl.cliente_id) end as produto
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
    where jsonb_typeof(cc.produtos_pendentes_ref) = 'object'
      and pr.id::text in (select jsonb_object_keys(cc.produtos_pendentes_ref))
      and pr.empresa_id = v_empresa_id
  ) lk on true
  where cc.campanha_id = p_campanha_id
    and cc.recomprado_em is null
    and not cc.grupo_controle
    and (not v_cita_ultimo or up.produto is not null or cc.enviado_em is not null)
  order by case when v_menor_primeiro then -cc.prioridade_ordenacao else cc.prioridade_ordenacao end desc nulls last,
    cc.criado_em desc;
end;
$function$;
