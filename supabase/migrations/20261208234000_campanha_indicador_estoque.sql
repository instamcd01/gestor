-- Natal 1º toque (Lucas, 08/12): quem está sem o produto em estoque continua na lista, com indicador.
-- listar_contatos_campanha devolve estoque_ultimo_produto (null = campanha não cita o último pedido).
-- O envio oficial continua pulando quem está sem estoque.
-- Granel: olha o estoque da própria unidade (o filho é a fonte real; o pai é arredondado pra baixo).
create or replace function public._campanha_ultimo_produto(p_cliente_id uuid)
returns table(nome text, estoque integer)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select public._nome_produto_mensagem(pr.nome), x.est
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
  limit 1
$function$;
revoke all on function public._campanha_ultimo_produto(uuid) from public, anon, authenticated;

create or replace function public._campanha_produto_ultimo_pedido(p_cliente_id uuid)
returns text
language sql
stable
security definer
set search_path to 'public'
as $function$
  select u.nome from public._campanha_ultimo_produto(p_cliente_id) u where u.estoque > 0
$function$;

do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.listar_contatos_campanha(uuid)'::regprocedure);
  if position('estoque_ultimo_produto' in d) > 0 then return; end if;
  n := replace(d, 'produtos_links jsonb)', 'produtos_links jsonb, estoque_ultimo_produto integer)');
  n := replace(n, E'    lk.produtos_links\n  from campanha_contatos cc', E'    lk.produtos_links,\n    up.estoque\n  from campanha_contatos cc');
  n := replace(n, 'select case when v_cita_ultimo then public._campanha_produto_ultimo_pedido(cl.cliente_id) end as produto',
    'select u.nome as produto, u.estoque from public._campanha_ultimo_produto(cl.cliente_id) u where v_cita_ultimo');
  if position('estoque_ultimo_produto' in n) = 0 or position('up.estoque' in n) = 0
     or position('_campanha_ultimo_produto(' in n) = 0 then raise exception 'listar: ponto de troca não encontrado'; end if;
  drop function public.listar_contatos_campanha(uuid);
  execute n;
  revoke all on function public.listar_contatos_campanha(uuid) from public, anon;
  grant execute on function public.listar_contatos_campanha(uuid) to authenticated, service_role;
end
$do$;
