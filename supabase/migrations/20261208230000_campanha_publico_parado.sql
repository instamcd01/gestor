-- Natal 1º toque mostrava quem tinha acabado de comprar (Lucas, 08/12). Duas causas:
--  1) a lista foi montada em 05/12 e ficou congelada: quem comprou depois continuava nela;
--  2) os "45 dias parado" olhavam só uma ficha: cliente do Kyte com conta nova no site parecia parado.
-- Agora a campanha guarda a regra (publico_parado_dias) e ela é conferida na hora de listar, liberar e enviar,
-- somando todas as fichas da pessoa (pessoa_id, celular, telefone do Kyte e CPF) e todos os canais.

alter table public.campanhas_ativacao add column if not exists publico_parado_dias integer;
comment on column public.campanhas_ativacao.publico_parado_dias is
  'Se preenchido, só recebe quem está sem pedido (qualquer canal, qualquer ficha da pessoa) há N dias. Conferido na hora de listar e enviar.';

update public.campanhas_ativacao set publico_parado_dias = 45
 where origem_sistema in ('natal_estoque', 'natal_presente', 'reativacao_voltei');

create or replace function public._campanha_comprou_recente(p_empresa_id uuid, p_cliente_id uuid, p_telefone text, p_dias integer)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select p_dias is not null and exists (
    select 1
    from pedidos p
    join clientes c on c.id = p.cliente_id
    left join clientes r on r.id = p_cliente_id
    where p.empresa_id = p_empresa_id and p.deleted_at is null
      and p.created_at > now() - make_interval(days => p_dias)
      and coalesce(p.status, '') not in ('cancelado', 'aguardando_pagamento')
      and (c.id = r.id
        or coalesce(c.pessoa_id, c.id) = coalesce(r.pessoa_id, r.id)
        or (length(regexp_replace(coalesce(r.cpf, ''), '\D', '', 'g')) = 11
            and regexp_replace(coalesce(c.cpf, ''), '\D', '', 'g') = regexp_replace(r.cpf, '\D', '', 'g'))
        or (length(regexp_replace(coalesce(p_telefone, ''), '\D', '', 'g')) >= 11
            and right(regexp_replace(p_telefone, '\D', '', 'g'), 11) in (
              right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 11),
              right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 11),
              right(regexp_replace(coalesce(c.whatsapp_informado, ''), '\D', '', 'g'), 11)))))
$function$;
revoke all on function public._campanha_comprou_recente(uuid, uuid, text, integer) from public, anon, authenticated;

-- "Da última vez você levou X": último pedido da PESSOA (todas as fichas), não só da ficha da lista
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public._campanha_produto_ultimo_pedido(uuid)'::regprocedure);
  if position('pessoa_id' in d) = 0 then
    n := replace(d, 'where p.cliente_id = p_cliente_id and',
      'where p.cliente_id in (select c.id from clientes c where c.id = pessoa_canonica_id(p_cliente_id) or c.pessoa_id = pessoa_canonica_id(p_cliente_id)) and');
    if n = d then raise exception 'produto: ponto de troca não encontrado'; end if;
    execute n;
  end if;

  d := pg_get_functiondef('public.listar_contatos_campanha(uuid)'::regprocedure);
  if position('_campanha_comprou_recente' in d) = 0 then
    n := replace(d, '  v_menor_primeiro boolean;', E'  v_menor_primeiro boolean;\n  v_parado_dias integer;');
    n := replace(n, $a$('natal_estoque', 'natal_presente'), false)
    into v_empresa_id, v_cita_ultimo, v_menor_primeiro$a$, $b$('natal_estoque', 'natal_presente'), false), ca.publico_parado_dias
    into v_empresa_id, v_cita_ultimo, v_menor_primeiro, v_parado_dias$b$);
    n := replace(n, 'and (not v_cita_ultimo or up.produto is not null or cc.enviado_em is not null)',
      E'and (not v_cita_ultimo or up.produto is not null or cc.enviado_em is not null)\n    and (v_parado_dias is null or cc.enviado_em is not null\n         or not public._campanha_comprou_recente(v_empresa_id, cl.cliente_id, cc.telefone, v_parado_dias))');
    if position('v_parado_dias integer' in n) = 0 or position('v_menor_primeiro, v_parado_dias' in n) = 0
       or position('_campanha_comprou_recente' in n) = 0 then raise exception 'listar: ponto de troca não encontrado'; end if;
    execute n;
  end if;

  d := pg_get_functiondef('public.campanha_liberar_envio_oficial(uuid,integer,integer)'::regprocedure);
  if position('_campanha_comprou_recente' in d) = 0 then
    n := replace(d, 'and public._whatsapp_nao_atender(cc.empresa_id, cc.telefone) is null',
      E'and public._whatsapp_nao_atender(cc.empresa_id, cc.telefone) is null\n      and not public._campanha_comprou_recente(cc.empresa_id, cc.cliente_id, cc.telefone, v_camp.publico_parado_dias)');
    if n = d then raise exception 'liberar: ponto de troca não encontrado'; end if;
    execute n;
  end if;

  d := pg_get_functiondef('public.campanha_previa_envio_oficial(uuid)'::regprocedure);
  if position('_campanha_comprou_recente' in d) = 0 then
    n := replace(d, $a$'g')) >= 12
    and exists$a$, $b$'g')) >= 12
    and not public._campanha_comprou_recente(cc.empresa_id, cc.cliente_id, cc.telefone, v_camp.publico_parado_dias)
    and exists$b$);
    if n = d then raise exception 'prévia: ponto de troca não encontrado'; end if;
    execute n;
  end if;

  d := pg_get_functiondef('public.campanhas_pendentes_envio_automatico(integer)'::regprocedure);
  if position('_campanha_comprou_recente' in d) = 0 then
    n := replace(d, '      and cc.envio_auto_tentativas < 3',
      E'      and cc.envio_auto_tentativas < 3\n      and (ca.publico_parado_dias is null\n           or not public._campanha_comprou_recente(cc.empresa_id, cc.cliente_id, cc.telefone, ca.publico_parado_dias))');
    if n = d then raise exception 'fila: ponto de troca não encontrado'; end if;
    execute n;
  end if;
end
$do$;
