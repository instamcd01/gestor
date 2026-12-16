-- Ensaio de Natal (16/12): convite em lote pelo modelo da Meta ensaio_natal_convite_v1 (MARKETING, botões
-- Quero!/Agora não; enviado pra análise em 16/12). Serve pros clientes de dezembro e como 2º toque do Natal.
-- Público: pediu em dezembro fora do iFood/99, aceita WhatsApp, tem conversa com a loja e ainda não está no
-- ensaio. Pablo (…977174825) fica de fora por decisão do Lucas (15/12).
-- Cria a linha 'convidado' (é ela que faz o botão Quero! cair no fluxo do ensaio) e põe o modelo na fila que o
-- workflow n8n do ensaio envia a cada 15 s. Nada roda sozinho: chamar à mão.
--   select ensaio_natal_convidar_lote('5521998877477');  -- teste: só o número informado, ignora o público
--   select ensaio_natal_convidar_lote(null, true);        -- prévia: conta e lista, não envia
--   select ensaio_natal_convidar_lote();                  -- dispara pra todos

create or replace function public._ensaio_natal_convite_modelo()
 returns jsonb
 language sql
 immutable
as $function$
  select jsonb_build_object('type', 'template', 'template', jsonb_build_object(
    'name', 'ensaio_natal_convite_v1', 'language', jsonb_build_object('code', 'pt_BR'),
    'components', jsonb_build_array(
      jsonb_build_object('type', 'button', 'sub_type', 'quick_reply', 'index', '0',
        'parameters', jsonb_build_array(jsonb_build_object('type', 'payload', 'payload', 'ensaio_quero'))),
      jsonb_build_object('type', 'button', 'sub_type', 'quick_reply', 'index', '1',
        'parameters', jsonb_build_array(jsonb_build_object('type', 'payload', 'payload', 'ensaio_nao'))))));
$function$;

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
    with alvo as (
      (select distinct on (right(regexp_replace(c.telefone, '\D', '', 'g'), 9))
             c.id cliente_id, c.nome, regexp_replace(c.telefone, '\D', '', 'g') tel, p.id pedido_id
        from pedidos p join clientes c on c.id = p.cliente_id
       where p_so_telefone is null
         and p.empresa_id = v_emp and p.created_at >= '2026-12-01' and coalesce(p.origem_tipo, '') <> 'marketplace'
         and p.status <> 'cancelado' and coalesce(c.aceita_lembrete_whatsapp, false)
         and length(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g')) >= 10
       order by right(regexp_replace(c.telefone, '\D', '', 'g'), 9), p.created_at desc)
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
