-- Ensaio de Natal: convite em lote passa a incluir clientes de iFood e 99 de dezembro (pedido do Lucas, 16/12),
-- mas só quem já escreveu pra loja no WhatsApp por conta própria (número dado por ele, não tirado da plataforma).
-- Número mascarado 0800 fica fora. Um convite por telefone, mesmo se pediu em mais de um canal.

create or replace function public.ensaio_natal_convidar_lote(p_so_telefone text default null, p_previa boolean default false)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_emp constant uuid := '3bce0e24-2868-49f3-a9dd-eed921ffc8e4';  -- Delivery Pet
  v_fora constant text[] := array['977174825'];                    -- Pablo (decisão do Lucas, 15/12)
  r record;
  v_cv uuid;
  v_n int := 0;
  v_sem_conversa int := 0;
  v_lista jsonb := '[]'::jsonb;
  v_atraso int := 0;
begin
  if now() > timestamptz '2026-12-23 23:59:00-03' then
    return jsonb_build_object('ok', false, 'motivo', 'campanha do ensaio acabou em 23/12');
  end if;

  for r in
    with base as (
      select c.id cliente_id, c.nome, regexp_replace(c.telefone, '\D', '', 'g') tel, p.id pedido_id, p.created_at
        from pedidos p join clientes c on c.id = p.cliente_id
       where p_so_telefone is null
         and p.empresa_id = v_emp and p.created_at >= '2026-12-01' and p.status <> 'cancelado'
         and length(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g')) >= 10
         and regexp_replace(c.telefone, '\D', '', 'g') !~ '^(55)?0?800'
         and (
           -- loja/site: aceitou aviso pelo WhatsApp
           (coalesce(p.origem_tipo, '') <> 'marketplace' and coalesce(c.aceita_lembrete_whatsapp, false))
           -- iFood/99 (pedido do Lucas, 16/12): só quem já escreveu pra loja no WhatsApp por conta própria
           or (p.origem_tipo = 'marketplace' and exists (
                 select 1 from conversas cv join mensagens mg on mg.conversa_id = cv.id
                  where cv.empresa_id = v_emp and mg.direcao = 'incoming'
                    and right(regexp_replace(cv.telefone, '\D', '', 'g'), 9) = right(regexp_replace(c.telefone, '\D', '', 'g'), 9)))
         )
    ),
    alvo as (
      (select distinct on (right(b.tel, 9)) b.cliente_id, b.nome, b.tel, b.pedido_id
         from base b order by right(b.tel, 9), b.created_at desc)
      union all
      select (select id from clientes where empresa_id = v_emp and right(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), 9) = right(p_so_telefone, 9) limit 1),
             'teste', regexp_replace(p_so_telefone, '\D', '', 'g'), null::uuid
       where p_so_telefone is not null
    )
    select a.*, case when length(a.tel) = 11 then '55' || a.tel else a.tel end tel55 from alvo a
     where not (right(a.tel, 9) = any (v_fora))
       and (p_so_telefone is not null or not exists (select 1 from ensaio_natal e where e.empresa_id = v_emp and right(e.telefone, 9) = right(a.tel, 9)))
  loop
    v_cv := null;
    select id into v_cv from conversas where empresa_id = v_emp and right(regexp_replace(telefone, '\D', '', 'g'), 9) = right(r.tel, 9)
     order by updated_at desc limit 1;
    if v_cv is null then v_sem_conversa := v_sem_conversa + 1; continue; end if;
    v_n := v_n + 1;
    v_lista := v_lista || jsonb_build_object('nome', r.nome, 'final', right(r.tel, 4));
    if p_previa then continue; end if;
    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, pedido_id, status)
    values (v_emp, r.cliente_id, v_cv, r.tel55, r.pedido_id, 'convidado');
    -- espaça os envios (2 s) pra não chegar tudo de uma vez na Meta
    perform _ensaio_natal_enviar(v_emp, v_cv, r.tel55, _ensaio_natal_convite_modelo(), v_atraso);
    v_atraso := v_atraso + 2;
  end loop;
  return jsonb_build_object('ok', true, 'previa', p_previa, 'convidados', v_n, 'sem_conversa', v_sem_conversa, 'lista', v_lista);
end $function$;

revoke all on function public.ensaio_natal_convidar_lote(text, boolean) from public, anon, authenticated;
