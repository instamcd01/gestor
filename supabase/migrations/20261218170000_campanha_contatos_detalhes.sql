-- 18/12 (Lucas): mais informação no card de cada contato da campanha — compras (histórico
-- todo, último pedido com itens e canal), pets (cadastrados ou, sem cadastro, a espécie que
-- ele compra) e contato recente (última mensagem no WhatsApp e outras campanhas que recebeu,
-- com ou sem resposta). Função à parte de listar_contatos_campanha: o app busca depois e
-- completa o card; se falhar, a lista continua funcionando como antes.
-- Tudo em conjunto (hash join por celular), nada de subconsulta por contato: a 1ª versão
-- comparava telefone linha a linha e estourava o tempo com 516 contatos.
create or replace function public.campanha_contatos_detalhes(p_campanha_id uuid)
returns table(contato_id uuid, detalhes jsonb)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_empresa_id uuid;
begin
  select ca.empresa_id into v_empresa_id from campanhas_ativacao ca where ca.id = p_campanha_id;
  if v_empresa_id is null or v_empresa_id <> get_empresa_id() then
    raise exception 'Campanha não encontrada';
  end if;

  return query
  with cc as materialized (
    select c.id, c.cliente_id, right(regexp_replace(c.telefone, '\D', '', 'g'), 9) as tel9
    from campanha_contatos c where c.campanha_id = p_campanha_id
  ),
  clis as materialized (
    select c.id, right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 9) as tel9
    from clientes c where c.empresa_id = v_empresa_id and c.deleted_at is null
  ),
  -- o mesmo cliente pode ter cadastro em mais de um canal (site, iFood, loja): junta pelo celular
  cli as materialized (
    select cc.id as contato_id, clis.id as cliente_id from cc join clis on clis.id = cc.cliente_id
    union
    select cc.id, clis.id from cc join clis on clis.tel9 = cc.tel9 where length(cc.tel9) = 9
  ),
  ped as materialized (
    select cli.contato_id, p.id, p.created_at, p.valor_total, coalesce(p.canal_venda, p.origem) as canal
    from cli join pedidos p on p.cliente_id = cli.cliente_id
    where p.empresa_id = v_empresa_id and p.deleted_at is null
      and p.status not in ('cancelado', 'aguardando_pagamento')
  ),
  resumo as (
    select contato_id, count(*) as qtd, sum(valor_total) as total, min(created_at) as primeiro
    from ped group by contato_id
  ),
  ultimo as materialized (
    select distinct on (contato_id) contato_id, id, created_at, canal, valor_total
    from ped order by contato_id, created_at desc
  ),
  itens as (
    select u.contato_id, string_agg(x.txt, ', ' order by x.subtotal desc) as itens
    from ultimo u
    cross join lateral (
      select case when ip.quantidade > 1 then ip.quantidade || 'x ' else '' end || pr.nome as txt, ip.subtotal
      from itens_pedido ip join produtos pr on pr.id = ip.produto_id
      where ip.pedido_id = u.id order by ip.subtotal desc limit 3) x
    group by u.contato_id
  ),
  esp as (
    select p.contato_id,
      case when bool_or(pr.especie in ('Cães', 'cao')) and bool_or(pr.especie in ('Gatos', 'gato')) then 'cão e gato'
           when bool_or(pr.especie in ('Cães', 'cao')) then 'cão'
           when bool_or(pr.especie in ('Gatos', 'gato')) then 'gato' end as compra_para
    from ped p join itens_pedido ip on ip.pedido_id = p.id join produtos pr on pr.id = ip.produto_id
    where pr.especie in ('Cães', 'Gatos', 'cao', 'gato')
    group by p.contato_id
  ),
  pt as (
    select cli.contato_id,
      string_agg(pe.nome || coalesce(' (' || nullif(concat_ws(', ', pe.especie, pe.raca), '') || ')', ''), ', ') as pets
    from cli join pets pe on pe.cliente_id = cli.cliente_id
    group by cli.contato_id
  ),
  conv as materialized (
    select cv.id, right(regexp_replace(coalesce(cv.telefone, ''), '\D', '', 'g'), 9) as tel9
    from conversas cv where cv.empresa_id = v_empresa_id
  ),
  msg as materialized (
    select conv.tel9, m.created_at, m.direcao, m.tipo, m.conteudo, m.transcricao
    from conv join mensagens m on m.conversa_id = conv.id
    where conv.tel9 in (select cc.tel9 from cc where length(cc.tel9) = 9)
  ),
  um as (
    select distinct on (tel9) tel9, created_at,
      case when direcao = 'incoming' then 'cliente' else 'loja' end as de,
      left(regexp_replace(coalesce(nullif(conteudo, ''), nullif(transcricao, ''), '[' || tipo || ']'), '\s+', ' ', 'g'), 90) as texto
    from msg order by tel9, created_at desc
  ),
  outras as (
    select o.tel9, jsonb_agg(jsonb_build_object('nome', o.nome, 'enviado_em', o.enviado_em, 'respondeu', o.respondeu)
                             order by o.enviado_em desc) filter (where o.rn <= 3) as lista
    from (
      select x.*, row_number() over (partition by x.tel9 order by x.enviado_em desc) as rn,
        exists (select 1 from msg where msg.tel9 = x.tel9 and msg.direcao = 'incoming'
                  and msg.created_at between x.enviado_em and x.enviado_em + interval '3 days') as respondeu
      from (
        select right(regexp_replace(c2.telefone, '\D', '', 'g'), 9) as tel9, ca2.nome, c2.enviado_em
        from campanha_contatos c2 join campanhas_ativacao ca2 on ca2.id = c2.campanha_id
        where c2.empresa_id = v_empresa_id and c2.campanha_id <> p_campanha_id
          and c2.enviado_em > now() - interval '90 days'
      ) x
      where x.tel9 in (select cc.tel9 from cc where length(cc.tel9) = 9)
    ) o
    group by o.tel9
  )
  select cc.id,
    jsonb_strip_nulls(jsonb_build_object(
      'pedidos', coalesce(r.qtd, 0),
      'total_gasto', r.total,
      'primeiro_pedido_em', r.primeiro,
      'ultimo_pedido_em', u.created_at,
      'ultimo_canal', u.canal,
      'ultimo_valor', u.valor_total,
      'ultimo_itens', i.itens,
      'pets', pt.pets,
      'compra_para', esp.compra_para,
      'ultima_msg_em', um.created_at,
      'ultima_msg_de', um.de,
      'ultima_msg_texto', um.texto,
      'outras_campanhas', ou.lista
    ))
  from cc
  left join resumo r on r.contato_id = cc.id
  left join ultimo u on u.contato_id = cc.id
  left join itens i on i.contato_id = cc.id
  left join esp on esp.contato_id = cc.id
  left join pt on pt.contato_id = cc.id
  left join um on um.tel9 = cc.tel9 and length(cc.tel9) = 9
  left join outras ou on ou.tel9 = cc.tel9 and length(cc.tel9) = 9;
end;
$function$;

grant execute on function public.campanha_contatos_detalhes(uuid) to authenticated;
