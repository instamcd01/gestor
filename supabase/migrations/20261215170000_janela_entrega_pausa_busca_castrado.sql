-- 15/12 (conversa real 13:58): loja em pausa 12:35–17:00 e a atendente disse "já deixo agendado pra
-- entrega a partir das 14h". _janela_entrega só olhava o horário de funcionamento e ignorava pausas.
-- 1) _janela_entrega pula pausas (canal próprio) que cobrem a janela; usado pela atendente (contexto),
--    pelo frete e pelo pedido agendado (chamar_dono).
create or replace function public._janela_entrega(p_empresa uuid, p_horario text default null::text)
 returns jsonb
 language plpgsql
 stable
 set search_path to 'public'
as $function$
declare
  v_h jsonb;
  v_agora timestamp := now() at time zone 'America/Sao_Paulo';
  v_hora int := nullif(substring(coalesce(p_horario, '') from '(\d{1,2})'), '')::int;
  v_dias text[] := array['domingo','segunda','terca','quarta','quinta','sexta','sabado'];
  v_d date;
  v_cfg jsonb;
  v_ini timestamp;
  v_fecha timestamp;
  v_pf timestamp;
begin
  select horario_funcionamento into v_h from empresas where id = p_empresa;
  if v_hora is not null and (v_hora < 0 or v_hora > 23) then v_hora := null; end if;
  for i in 0..8 loop
    v_d := v_agora::date + i;
    v_cfg := v_h -> v_dias[extract(dow from v_d)::int + 1];
    continue when v_cfg is null or not coalesce((v_cfg->>'aberto')::boolean, false);
    v_ini := v_d + (v_cfg->>'abre')::time;
    v_fecha := v_d + (v_cfg->>'fecha')::time;
    if v_hora is not null then v_ini := greatest(v_ini, v_d + make_time(v_hora, 0, 0)); end if;
    if i = 0 then v_ini := greatest(v_ini, date_trunc('hour', v_agora) + interval '1 hour'); end if;
    -- pausas (inclusive encadeadas) que pegam a janela empurram o início pro fim delas, na hora cheia
    loop
      select max(p.fim at time zone 'America/Sao_Paulo') into v_pf
        from pausas_loja p
       where p.empresa_id = p_empresa and p.status in ('agendada', 'ativa')
         and (p.canais is null or 'proprios' = any(p.canais))
         and (p.inicio at time zone 'America/Sao_Paulo') < v_ini + interval '1 hour'
         and (p.fim at time zone 'America/Sao_Paulo') > v_ini;
      exit when v_pf is null;
      v_ini := case when v_pf = date_trunc('hour', v_pf) then v_pf else date_trunc('hour', v_pf) + interval '1 hour' end;
    end loop;
    if v_ini + interval '1 hour' <= v_fecha + interval '30 minutes' then
      return jsonb_build_object('inicio', v_ini, 'fim', v_ini + interval '1 hour',
        'texto', _dia_rotulo(v_d) || ' entre ' || _hora_bonita(v_ini::time) || ' e ' || _hora_bonita((v_ini + interval '1 hour')::time));
    end if;
  end loop;
  return null;
end $function$;

-- 2) criar_pedido_whatsapp "agendar pra abertura": usa a mesma janela (respeita pausa; numa pausa no
--    meio do dia agenda pra hoje depois dela, não pra abertura de amanhã). Sem janela: regra antiga.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.criar_pedido_whatsapp'::regproc);
  n := replace(d,
    $a$    while v_tentativas < 8 and v_agendado_inicio is null loop$a$,
    $b$    v_agendado_inicio := ((_janela_entrega(p_empresa_id, null)->>'inicio')::timestamp) at time zone 'America/Sao_Paulo';
    while v_tentativas < 8 and v_agendado_inicio is null loop$b$);
  if n = d then raise exception 'laço do agendamento não encontrado em criar_pedido_whatsapp'; end if;
  execute n;
end $mig$;

-- 3) Busca "ração gato adulto castrado": ração de castrado não tem "adulto" no nome, nenhum produto
--    tinha as 4 palavras e a busca descartava "castrado" (a mais rara) → mostrava ração comum.
--    Castrado já é adulto: com "castrado" na busca, "adulto" sai.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_buscar_produto'::regproc);
  n := replace(d,
    $a$      -- 25/11 (Isabelle: "ração cão sênior porte pequeno dentes sensíveis"): palavra que nenhum produto tem não derruba a busca$a$,
    $b$      -- 15/12: "gato adulto castrado" — castrado já é adulto e a ração de castrado não diz "adulto" no nome
      if exists (select 1 from unnest(v_st) t where t like 'castrad%') then
        select array_agg(t) into v_st from unnest(v_st) t where t not like 'adult%';
      end if;
      -- 25/11 (Isabelle: "ração cão sênior porte pequeno dentes sensíveis"): palavra que nenhum produto tem não derruba a busca$b$);
  if n = d then raise exception 'ponto de inserção não encontrado em whatsapp_atendente_buscar_produto'; end if;
  execute n;
end $mig$;
