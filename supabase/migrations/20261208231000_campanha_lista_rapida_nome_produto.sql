-- 1) listar_contatos_campanha levava ~4,4 s (limite 8 s): varria clientes por telefone mesmo quando o contato
--    já tem cliente_id. Agora só procura por telefone quem não tem ficha ligada. Resultado igual.
-- 2) Nome do produto na mensagem: tira a marca depois de "—" e não corta palavra no meio ("...Sabor Carne 15").
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.listar_contatos_campanha(uuid)'::regprocedure);
  if position(') cl0 on true' in d) = 0 then
    n := replace(d, $a$  from campanha_contatos cc
  left join lateral ($a$, $b$  from campanha_contatos cc
  left join lateral (
    select c.id as cliente_id, c.nome::text as nome_cliente, c.auth_user_id is not null as ativou
    from clientes c
    where c.id = cc.cliente_id and c.empresa_id = v_empresa_id and c.deleted_at is null
  ) cl0 on true
  left join lateral ($b$);
    n := replace(n, $a$    where c.empresa_id = v_empresa_id and c.deleted_at is null
      and (c.id = cc.cliente_id
        or right($a$, $b$    where cl0.cliente_id is null and c.empresa_id = v_empresa_id and c.deleted_at is null
      and (right($b$);
    n := replace(n, $a$    order by (c.id = cc.cliente_id) desc, (c.auth_user_id is not null) desc, c.created_at desc
    limit 1
  ) cl on true$a$, $b$    order by (c.auth_user_id is not null) desc, c.created_at desc
    limit 1
  ) clt on true
  cross join lateral (
    select coalesce(cl0.cliente_id, clt.cliente_id) as cliente_id,
      case when cl0.cliente_id is not null then cl0.nome_cliente else clt.nome_cliente end as nome_cliente,
      coalesce(cl0.ativou, clt.ativou) as ativou
  ) cl$b$);
    if position(') cl0 on true' in n) = 0 or position('where cl0.cliente_id is null' in n) = 0
       or position(') clt on true' in n) = 0 then raise exception 'listar: ponto de troca não encontrado'; end if;
    execute n;
  end if;
end
$do$;

create or replace function public._nome_produto_mensagem(p_nome text)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select case when length(x.n) <= 110 then x.n
    else regexp_replace(regexp_replace(left(x.n, 111), '\s+\S*$', ''), '(\s+(de|da|do|e|com|para|sabor|\+|—|–|-))+$', '', 'i') end
  from (select btrim(regexp_replace(regexp_replace(coalesce(p_nome, ''), '\s+[—–-]\s+[^—–-]+$', ''), '\s+', ' ', 'g')) as n) x
$function$;

do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public._campanha_produto_ultimo_pedido(uuid)'::regprocedure);
  if position('_nome_produto_mensagem' in d) = 0 then
    n := replace(d, $a$left(btrim(regexp_replace(regexp_replace(pr.nome, '\s+[–-]\s+[^–-]+$', ''), '\s+', ' ', 'g')), 80)$a$,
      'public._nome_produto_mensagem(pr.nome)');
    if n = d then raise exception 'produto: ponto de troca não encontrado'; end if;
    execute n;
  end if;
end
$do$;
