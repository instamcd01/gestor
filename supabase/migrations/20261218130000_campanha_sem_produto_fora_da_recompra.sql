-- Campanha fim de ano (18/12): entravam produtos sem como prever quando acabam (kit bandeja,
-- petisco, remédio de tratamento). Causa: produto sem ciclo próprio e sem "fora da recompra"
-- cai no ciclo padrão da loja (30 dias). A loja já marca quase todos os petiscos/farmácia/
-- acessórios como fora; 40 escaparam. Aqui:
--  1) marca esses 40 (mesmo critério já usado na loja);
--  2) a campanha que cita produto ignora produto marcado, tanto no previsto quanto no último pedido.
update produtos pr set excluir_ciclo_recompra = true
where pr.empresa_id = (select empresa_id from campanhas_ativacao where id = 'c7f844a8-eaef-47ca-8091-685fc1583b2b')
  and pr.deleted_at is null and pr.ciclo_recompra_dias is null and not pr.excluir_ciclo_recompra
  and ( pr.nome ~* '^(kit )?bandeja'
     or pr.categoria in ('Educadores, Repelentes e Atrativos','Beleza e Limpeza','Farmácia','Petiscos para Cães','Petiscos para Gatos')
     or pr.nome ~* '^antiparasit[aá]rio ivercanis'
     or pr.nome ~* 'lav[aá]vel' );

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
      and not pr.excluir_ciclo_recompra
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
  join produtos pr on pr.id = ip.produto_id and not pr.excluir_ciclo_recompra
  cross join lateral (
    select case when pr.ativo and pr.deleted_at is null then
      greatest((select coalesce(sum(e.quantidade_atual - coalesce(e.quantidade_reservada, 0)), 0)
                  from estoque e where e.produto_id = pr.id), 0)::integer else 0 end as est) x
  order by (x.est > 0) desc, ip.subtotal desc nulls last
  limit 1;
end;
$function$;

