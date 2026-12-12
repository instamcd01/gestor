-- Pausas grudadas (ex.: véspera 14h→00h + Natal 00h→00h, recesso + véspera do Ano Novo).
-- Achados no teste de 12/12 (fim de ano):
-- 1) 99Food: na virada, a pausa que termina mandava REABRIR e a que começa mandava FECHAR no
--    mesmo instante (n8n assíncrono) -> a loja podia ficar aberta no 99 no feriado.
--    Agora: se outra pausa cobre o fim desta, a interrupção do 99 só é marcada como finalizada.
-- 2) "Volta às 00:00": o aviso usava o fim da pausa, não a reabertura real.
--    loja_proxima_abertura passa a pular pausas e mostra a data quando não é hoje/amanhã;
--    site (pausa_ativa.volta), trava do pedido e atendente usam ela.
-- 3) Atendente: horarios_especiais só listava feriados; agora inclui as outras pausas
--    dos próximos 7 dias (ex.: recesso 28 a 30/12).

create or replace function public.propagar_pausa_marketplace()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if NEW.status = 'ativa' and (TG_OP = 'INSERT' or OLD.status is distinct from 'ativa') then
    insert into public.marketplace_interrupcoes (empresa_id, marketplace_id, motivo, inicio, fim, origem_pausa_id)
    select NEW.empresa_id, emc.marketplace_id,
           coalesce(NEW.motivo, 'Pausa programada'), NEW.inicio, NEW.fim, NEW.id
    from public.empresa_marketplace_config emc
    where emc.empresa_id = NEW.empresa_id and emc.ativo = true
      and (NEW.canais is null or emc.marketplace_id::text = any(NEW.canais));
  end if;

  if NEW.status = 'cancelada' and OLD.status in ('agendada', 'ativa') then
    update public.marketplace_interrupcoes
    set status = 'cancelada'
    where origem_pausa_id = NEW.id and status in ('pendente', 'ativa');
  end if;

  -- Fim natural da pausa: o iFood encerra a interrupção sozinho (tem horário de fim),
  -- só marca 'finalizada' sem chamar nada. A 99Food não tem fim automático
  -- (setStatus offline fica offline), então volta a loja pelo mesmo caminho do cancelar —
  -- MENOS quando outra pausa já cobre o fim desta (pausas grudadas): aí a loja continua
  -- fechada e a pausa seguinte cuida do 99 (12/12).
  if NEW.status = 'finalizada' and OLD.status = 'ativa' then
    update public.marketplace_interrupcoes mi
    set status = case
      when mi.marketplace_id = 'd4811153-e210-47b0-b910-ee0440914f60' then 'finalizada'
      when exists (
        select 1 from public.pausas_loja p2
        where p2.empresa_id = NEW.empresa_id and p2.id <> NEW.id
          and p2.status in ('agendada', 'ativa')
          and p2.inicio <= NEW.fim + interval '1 minute' and p2.fim > NEW.fim
          and (p2.canais is null or mi.marketplace_id::text = any(p2.canais))
      ) then 'finalizada'
      else 'cancelada' end
    where mi.origem_pausa_id = NEW.id and mi.status = 'ativa';
  end if;

  return NEW;
end;
$function$;

-- Próxima abertura real: horário de funcionamento + pausas (site/WhatsApp).
create or replace function public.loja_proxima_abertura(p_empresa_id uuid)
 returns text
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_h jsonb;
  v_agora timestamp := now() at time zone 'America/Sao_Paulo';
  v_dias text[] := array['domingo','segunda','terca','quarta','quinta','sexta','sabado'];
  v_nomes text[] := array['domingo','segunda','terça','quarta','quinta','sexta','sábado'];
  v_d date;
  v_dia jsonb;
  v_t timestamp;
  v_fecha timestamp;
  v_fim timestamp;
  v_hora text;
  i int;
  k int;
begin
  select horario_funcionamento into v_h from empresas where id = p_empresa_id;
  for i in 0..14 loop
    v_d := v_agora::date + i;
    v_dia := v_h->v_dias[extract(dow from v_d)::int + 1];
    continue when not coalesce((v_dia->>'aberto')::boolean, false);
    v_t := greatest(v_d + (v_dia->>'abre')::time, v_agora);
    v_fecha := v_d + (v_dia->>'fecha')::time;
    continue when v_t >= v_fecha;
    -- pula pausas (encadeadas) que cobrem esse momento
    for k in 1..20 loop
      select max(p.fim at time zone 'America/Sao_Paulo') into v_fim
        from pausas_loja p
       where p.empresa_id = p_empresa_id and p.status in ('agendada', 'ativa')
         and (p.canais is null or 'proprios' = any(p.canais))
         and (p.inicio at time zone 'America/Sao_Paulo') <= v_t
         and (p.fim at time zone 'America/Sao_Paulo') > v_t;
      exit when v_fim is null;
      v_t := v_fim;
    end loop;
    continue when v_t >= v_fecha or v_t::date <> v_d;
    if v_t = v_agora then
      return null; -- aberta agora
    end if;
    v_hora := replace(to_char(v_t, 'HH24:MI'), ':00', 'h');
    return case when i = 0 then 'hoje'
                when i = 1 then 'amanhã (' || v_nomes[extract(dow from v_d)::int + 1] || ')'
                else v_nomes[extract(dow from v_d)::int + 1] || ' (' || to_char(v_d, 'DD/MM') || ')' end
           || ' às ' || v_hora;
  end loop;
  return null;
end $function$;

-- Trava do pedido (site/WhatsApp): mensagem com a reabertura real.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public._finalizar_pedido_core'::regproc);
  n := replace(d,
    $a$    raise exception 'A loja está em pausa agora (%). Volta às %.',
      coalesce(v_pausa_motivo, 'motivo não informado'),
      to_char(v_pausa_fim at time zone 'America/Sao_Paulo', 'HH24:MI');$a$,
    $b$    raise exception 'A loja está em pausa agora (%). Volta %.',
      coalesce(v_pausa_motivo, 'motivo não informado'),
      coalesce(public.loja_proxima_abertura(p_empresa_id),
               'às ' || to_char(v_pausa_fim at time zone 'America/Sao_Paulo', 'HH24:MI'));$b$);
  if n = d then raise exception 'trecho da pausa não encontrado em _finalizar_pedido_core'; end if;
  execute n;
end $mig$;

-- Site: pausa_ativa ganha "volta" (texto pronto da reabertura real).
do $mig$
declare d text; n text;
begin
  d := pg_get_viewdef('public.catalogo_empresas_publico'::regclass);
  n := replace(d,
    $a$jsonb_build_object('motivo', p.motivo, 'fim', p.fim) AS jsonb_build_object$a$,
    $b$jsonb_build_object('motivo', p.motivo, 'fim', p.fim, 'volta', loja_proxima_abertura(empresas.id)) AS jsonb_build_object$b$);
  if n = d then raise exception 'pausa_ativa não encontrada na view'; end if;
  execute 'create or replace view public.catalogo_empresas_publico as ' || n;
end $mig$;

-- Atendente: pausas que não são feriado (ex.: recesso) entram em horarios_especiais.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  n := replace(d,
    $a$  v_area := informar_area_atendimento(v_cv.empresa_id);$a$,
    $b$  v_especiais := v_especiais || coalesce((
    select jsonb_agg(jsonb_build_object(
             'data', case when (p.fim at time zone 'America/Sao_Paulo')::date - (p.inicio at time zone 'America/Sao_Paulo')::date > 1
                          then to_char(p.inicio at time zone 'America/Sao_Paulo', 'DD/MM') || ' a ' || to_char((p.fim - interval '1 second') at time zone 'America/Sao_Paulo', 'DD/MM')
                          else to_char(p.inicio at time zone 'America/Sao_Paulo', 'DD/MM') end,
             'nome', coalesce(p.motivo, 'Pausa programada'),
             'funcionamento', case when (p.inicio at time zone 'America/Sao_Paulo')::time = '00:00' and (p.fim at time zone 'America/Sao_Paulo')::time = '00:00'
                                   then 'loja fechada'
                                   else 'sem atendimento das ' || to_char(p.inicio at time zone 'America/Sao_Paulo', 'HH24:MI') || ' às ' || to_char(p.fim at time zone 'America/Sao_Paulo', 'HH24:MI') end)
           order by p.inicio)
      from pausas_loja p
     where p.empresa_id = v_cv.empresa_id and p.status in ('agendada', 'ativa')
       and (p.canais is null or 'proprios' = any(p.canais))
       and p.fim > now() and p.inicio < now() + interval '7 days'
       and not exists (select 1 from datas_especiais_loja l where l.empresa_id = p.empresa_id and p.id = any(l.pausa_ids))), '[]'::jsonb);
  v_area := informar_area_atendimento(v_cv.empresa_id);$b$);
  if n = d then raise exception 'ponto de inserção não encontrado em whatsapp_atendente_preparar'; end if;
  execute n;
end $mig$;

-- Hora sem zero à esquerda ("8h", não "08h") — aplicado como migração separada loja_proxima_abertura_hora_sem_zero.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.loja_proxima_abertura'::regproc);
  n := replace(d, $a$replace(to_char(v_t, 'HH24:MI'), ':00', 'h')$a$, $b$replace(to_char(v_t, 'FMHH24:MI'), ':00', 'h')$b$);
  if n <> d then execute n; end if;
end $mig$;
