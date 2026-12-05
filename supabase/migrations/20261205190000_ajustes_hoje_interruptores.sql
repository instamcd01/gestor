-- "Hoje" em Domingo e feriado: um interruptor por ajuste + atalhos Domingo/Feriado.
-- Site/WhatsApp: prazo, taxa, frete grátis (ajustes_temporarios, voltam à meia-noite).
-- iFood (robô do Portal): pré-configuração, pedido mínimo, sair das promoções pagas
-- pela loja (voltam 23:25/23:26/23:27, os mesmos horários da agenda automática,
-- então não duplica com domingo/feriado).
-- Substitui ligar_modo_alta_demanda_hoje (botão único de 05/12, nunca publicado).

drop function if exists public.ligar_modo_alta_demanda_hoje(text);

-- Reverter só um tipo de ajuste do site (null = todos, como antes).
create or replace function public._reverter_ajustes_tipo(p_emp uuid, p_data date, p_tipo text, p_status_final text)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare a record; n int := 0; v_atual jsonb;
begin
  update ajustes_temporarios set status = 'cancelado', updated_at = now()
   where empresa_id = p_emp and data = p_data and status in ('agendado','pendente_robo')
     and (p_tipo is null or tipo = p_tipo);
  for a in select * from ajustes_temporarios where empresa_id = p_emp and data = p_data and status = 'ativo' and canal = 'proprios'
             and (p_tipo is null or tipo = p_tipo) loop
    if a.tipo = 'frete_gratis_minimo' then
      select to_jsonb(valor_minimo_frete_gratis) into v_atual from zonas_entrega where id = a.alvo_id;
      if v_atual = a.valor_novo then
        update zonas_entrega set valor_minimo_frete_gratis = (a.valor_original #>> '{}')::numeric, updated_at = now() where id = a.alvo_id;
        update ajustes_temporarios set status = p_status_final, updated_at = now() where id = a.id;
      else
        update ajustes_temporarios set status = 'pulado', detalhe = 'Valor mudou durante o dia; não voltei pra não desfazer a sua mudança.', updated_at = now() where id = a.id;
      end if;
    elsif a.tipo = 'prazo_entrega' then
      select jsonb_build_object('min', estimativa_min_min, 'max', estimativa_min_max) into v_atual from zonas_entrega where id = a.alvo_id;
      if v_atual = a.valor_novo then
        update zonas_entrega set estimativa_min_min = (a.valor_original->>'min')::int, estimativa_min_max = (a.valor_original->>'max')::int, updated_at = now() where id = a.alvo_id;
        update ajustes_temporarios set status = p_status_final, updated_at = now() where id = a.id;
      else
        update ajustes_temporarios set status = 'pulado', detalhe = 'Prazo mudou durante o dia; não voltei pra não desfazer a sua mudança.', updated_at = now() where id = a.id;
      end if;
    elsif a.tipo = 'taxa_entrega' then
      select to_jsonb(valor) into v_atual from zonas_entrega where id = a.alvo_id;
      if v_atual = a.valor_novo then
        update zonas_entrega set valor = (a.valor_original #>> '{}')::numeric, updated_at = now() where id = a.alvo_id;
        update ajustes_temporarios set status = p_status_final, updated_at = now() where id = a.id;
      else
        update ajustes_temporarios set status = 'pulado', detalhe = 'Taxa mudou durante o dia; não voltei pra não desfazer a sua mudança.', updated_at = now() where id = a.id;
      end if;
    end if;
    n := n + 1;
  end loop;
  return n;
end $function$;

create or replace function public._reverter_ajustes(p_emp uuid, p_data date, p_status_final text)
returns integer
language sql
security definer
set search_path to 'public'
as $function$ select public._reverter_ajustes_tipo(p_emp, p_data, null, p_status_final) $function$;

-- Estado atual de um interruptor (site: ajustes do dia; iFood: última tarefa do robô).
create or replace function public._ajuste_hoje_estado(p_emp uuid, p_chave text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_desde timestamptz := (v_hoje::timestamp - interval '1 hour') at time zone 'America/Sao_Paulo';
  v_cfg jsonb; v_tipo text; t record; v_ativos int; v_agend int; v_det text;
  v_total int; v_sair int; v_pend int; v_erro int; v_erro_txt text;
begin
  if p_chave in ('prazo','taxa','frete_gratis') then
    v_tipo := case p_chave when 'prazo' then 'prazo_entrega' when 'taxa' then 'taxa_entrega' else 'frete_gratis_minimo' end;
    select count(*) filter (where status = 'ativo'), count(*) filter (where status = 'agendado'),
           max(detalhe) filter (where status in ('ativo','agendado'))
      into v_ativos, v_agend, v_det
      from ajustes_temporarios where empresa_id = p_emp and data = v_hoje and canal = 'proprios' and tipo = v_tipo;
    return jsonb_build_object('ligado', v_ativos + v_agend > 0, 'status', case when v_agend > 0 then 'aguardando' when v_ativos > 0 then 'ok' end,
                              'detalhe', v_det, 'faixas', v_ativos + v_agend);
  end if;

  select ifood_portal_robo into v_cfg from empresas where id = p_emp;

  if p_chave in ('ifood_preconfig','ifood_minimo') then
    select * into t from ifood_portal_tarefas
     where empresa_id = p_emp and acao = case p_chave when 'ifood_preconfig' then 'usar_preconfig' else 'pedido_minimo' end
       and status <> 'cancelada' and executar_em >= v_desde and executar_em <= clock_timestamp()
     order by executar_em desc limit 1;
    if not found then return jsonb_build_object('ligado', false); end if;
    return jsonb_build_object(
      'ligado', case p_chave when 'ifood_preconfig' then t.parametros->>'nome' is distinct from v_cfg->>'preconfig_normal'
                             else (t.parametros->>'valor')::numeric is distinct from (v_cfg->>'pedido_minimo_normal')::numeric end,
      'valor', case p_chave when 'ifood_preconfig' then t.parametros->'nome' else t.parametros->'valor' end,
      'status', case t.status when 'ok' then 'ok' when 'erro' then 'erro' else 'aguardando' end,
      'erro', t.erro);
  end if;

  if p_chave = 'ifood_promocoes' then
    select count(*), count(*) filter (where u.parametros->>'modo' = 'sair'),
           count(*) filter (where u.status in ('pendente','executando')), count(*) filter (where u.status = 'erro'),
           max(u.erro) filter (where u.status = 'erro')
      into v_total, v_sair, v_pend, v_erro, v_erro_txt
      from jsonb_array_elements(coalesce(v_cfg->'promocoes_pagas_loja', '[]')) pr
      cross join lateral (select x.parametros, x.status, x.erro from ifood_portal_tarefas x
                           where x.empresa_id = p_emp and x.acao = 'promocao' and x.parametros->>'nome' = pr->>'nome'
                             and x.status <> 'cancelada' and x.executar_em >= v_desde and x.executar_em <= clock_timestamp()
                           order by x.executar_em desc limit 1) u;
    return jsonb_build_object('ligado', coalesce(v_sair, 0) > 0, 'saiu', coalesce(v_sair, 0),
      'total', jsonb_array_length(coalesce(v_cfg->'promocoes_pagas_loja', '[]')),
      'status', case when v_total = 0 then null when v_pend > 0 then 'aguardando' when v_erro > 0 then 'erro' else 'ok' end,
      'erro', v_erro_txt);
  end if;

  raise exception 'Ajuste desconhecido: %', p_chave;
end $function$;

-- Liga/desliga um interruptor de hoje.
create or replace function public.ajuste_hoje_definir(p_chave text, p_ligar boolean, p_perfil text default 'feriado')
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_emp uuid := public.get_empresa_id();
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_agora_local time := (now() at time zone 'America/Sao_Paulo')::time;
  v_fim_dia timestamptz;
  v_est jsonb; v_cfg jsonb; v_site jsonb; v_tipo text; it jsonb; n int := 0;
  v_acao text; v_param jsonb; v_param_normal jsonb; v_volta time; v_ini timestamptz := clock_timestamp();
  v_motivo text;
begin
  if v_emp is null then raise exception 'Sem loja'; end if;
  if public.get_papel() not in ('dono','gerente') then raise exception 'Só dono ou gerente pode mudar as configurações da loja'; end if;
  if p_perfil not in ('domingo','feriado') then raise exception 'Perfil inválido'; end if;
  v_motivo := 'manual ' || p_perfil || ' ' || to_char(v_hoje, 'DD/MM');
  v_fim_dia := ((v_hoje + 1)::timestamp) at time zone 'America/Sao_Paulo';

  v_est := public._ajuste_hoje_estado(v_emp, p_chave);
  -- já está como pedido: não refaz (evita o robô tentar sair de promoção que já saiu)
  if (v_est->>'ligado')::boolean = p_ligar and coalesce(v_est->>'status', '') <> 'erro'
     and not (p_ligar and p_chave in ('ifood_preconfig','ifood_minimo')) then
    return jsonb_build_object('ok', true, 'sem_mudanca', true);
  end if;

  -- ---------- site / WhatsApp ----------
  if p_chave in ('prazo','taxa','frete_gratis') then
    v_tipo := case p_chave when 'prazo' then 'prazo_entrega' when 'taxa' then 'taxa_entrega' else 'frete_gratis_minimo' end;
    if p_ligar then
      select coalesce(ajustes_site_alta_demanda->p_perfil, '{"prazo":30,"frete_gratis":20,"taxa_ate3km":1,"taxa_acima3km":2}'::jsonb)
        into v_site from empresas where id = v_emp;
      for it in select * from jsonb_array_elements(public._itens_ajuste_site(v_emp, v_site)) x where x->>'tipo' = v_tipo loop
        insert into ajustes_temporarios (empresa_id, data, canal, tipo, alvo_id, alvo_nome, valor_novo, inicio, fim, criado_por, detalhe)
        values (v_emp, v_hoje, 'proprios', v_tipo, (it->>'alvo_id')::uuid, it->>'alvo_nome', it->'para', now(), v_fim_dia, auth.uid(), 'manual: ' || p_perfil);
        n := n + 1;
      end loop;
      if n = 0 then raise exception 'Nada pra ajustar: o valor desse item no perfil % está zerado.', p_perfil; end if;
      perform public.processar_ajustes_temporarios();
    else
      n := public._reverter_ajustes_tipo(v_emp, v_hoje, v_tipo, 'revertido');
    end if;
    return jsonb_build_object('ok', true, 'faixas', n);
  end if;

  -- ---------- iFood (robô do Portal) ----------
  if p_chave not in ('ifood_preconfig','ifood_minimo','ifood_promocoes') then raise exception 'Ajuste desconhecido: %', p_chave; end if;
  select ifood_portal_robo into v_cfg from empresas where id = v_emp;
  if not coalesce((v_cfg->>'ativo')::boolean, false) or not exists (select 1 from ifood_portal_conexoes where empresa_id = v_emp) then
    raise exception 'O robô do iFood não está ligado/conectado (Integração iFood › Robôs do iFood).';
  end if;
  if p_ligar and v_agora_local >= time '23:00' then
    raise exception 'Depois das 23h não dá pra ligar no iFood: a volta ao normal é às 23h25.';
  end if;

  if p_chave = 'ifood_promocoes' then
    -- o que ainda não rodou fica sem efeito
    update ifood_portal_tarefas set status = 'cancelada', erro = 'substituída pelo ajuste de hoje'
     where empresa_id = v_emp and acao = 'promocao' and status = 'pendente' and executar_em <= clock_timestamp();
    insert into ifood_portal_tarefas (empresa_id, acao, parametros, executar_em, motivo)
    select v_emp, 'promocao', pr || jsonb_build_object('modo', case when p_ligar then 'sair' else 'participar' end),
           v_ini + (ord * interval '1 millisecond'), case when p_ligar then v_motivo else 'desligado à mão ' || to_char(v_hoje, 'DD/MM') end
      from jsonb_array_elements(coalesce(v_cfg->'promocoes_pagas_loja', '[]')) with ordinality a(pr, ord)
     -- desligar: só volta a participar de quem de fato saiu (se o "sair" nem rodou, já foi cancelado acima)
     where p_ligar or exists (select 1 from (select x.parametros->>'modo' as modo from ifood_portal_tarefas x
                                              where x.empresa_id = v_emp and x.acao = 'promocao' and x.parametros->>'nome' = pr->>'nome'
                                                and x.status <> 'cancelada' and x.executar_em <= clock_timestamp()
                                                and x.executar_em >= (v_hoje::timestamp - interval '1 hour') at time zone 'America/Sao_Paulo'
                                              order by x.executar_em desc limit 1) l where l.modo = 'sair');
    get diagnostics n = row_count;
    if p_ligar and n = 0 then raise exception 'Nenhuma promoção paga pela loja cadastrada no robô.'; end if;
    if p_ligar then
      -- volta 23:27 (mesmo horário da agenda automática; revive se tinha sido cancelada)
      insert into ifood_portal_tarefas (empresa_id, acao, parametros, executar_em, motivo)
      select v_emp, 'promocao', pr || '{"modo":"participar"}'::jsonb,
             (v_hoje::timestamp + time '23:27') at time zone 'America/Sao_Paulo' + (ord * interval '1 second'), 'volta manual ' || to_char(v_hoje, 'DD/MM')
        from jsonb_array_elements(coalesce(v_cfg->'promocoes_pagas_loja', '[]')) with ordinality a(pr, ord)
      on conflict (empresa_id, acao, executar_em) do update
        set parametros = excluded.parametros, motivo = excluded.motivo, status = 'pendente', tentativas = 0, erro = null, resultado = null
        where ifood_portal_tarefas.status = 'cancelada';
    else
      -- já voltou agora: a volta da noite não precisa (e daria erro: "Participar" não existe pra quem já participa)
      update ifood_portal_tarefas set status = 'cancelada', erro = 'desligado à mão antes'
       where empresa_id = v_emp and acao = 'promocao' and status = 'pendente'
         and executar_em > v_ini + interval '1 minute' and executar_em < v_fim_dia and parametros->>'modo' = 'participar';
    end if;
    return jsonb_build_object('ok', true, 'tarefas', n);
  end if;

  if p_chave = 'ifood_preconfig' then
    v_acao := 'usar_preconfig';
    v_param := jsonb_build_object('nome', v_cfg->>('preconfig_' || p_perfil), 'esperado_min', 59);
    v_param_normal := jsonb_build_object('nome', v_cfg->>'preconfig_normal', 'esperado_min', 29);
    v_volta := time '23:26';
  else
    v_acao := 'pedido_minimo';
    v_param := jsonb_build_object('valor', (v_cfg->>('pedido_minimo_' || p_perfil))::numeric);
    v_param_normal := jsonb_build_object('valor', (v_cfg->>'pedido_minimo_normal')::numeric);
    v_volta := time '23:25';
  end if;
  if coalesce(v_param->>'nome', v_param->>'valor') is null or coalesce(v_param_normal->>'nome', v_param_normal->>'valor') is null then
    raise exception 'Falta configurar esse item no robô do iFood (Robôs do iFood).';
  end if;
  -- ligado com o mesmo valor (ex.: DOMINGO já ativa): nada a fazer; valor diferente troca
  if p_ligar and (v_est->>'ligado')::boolean and coalesce(v_est->>'status', '') <> 'erro'
     and (v_est->>'valor') = coalesce(v_param->>'nome', v_param->>'valor') then
    return jsonb_build_object('ok', true, 'sem_mudanca', true);
  end if;

  update ifood_portal_tarefas set status = 'cancelada', erro = 'substituída pelo ajuste de hoje'
   where empresa_id = v_emp and acao = v_acao and status = 'pendente' and executar_em <= clock_timestamp();
  -- desligar: se o "ligar" nem chegou a rodar (cancelado acima), não há o que voltar
  if p_ligar or coalesce((public._ajuste_hoje_estado(v_emp, p_chave)->>'ligado')::boolean, false) then
    insert into ifood_portal_tarefas (empresa_id, acao, parametros, executar_em, motivo)
    values (v_emp, v_acao, case when p_ligar then v_param else v_param_normal end, v_ini,
            case when p_ligar then v_motivo else 'desligado à mão ' || to_char(v_hoje, 'DD/MM') end);
  end if;
  if p_ligar then
    insert into ifood_portal_tarefas (empresa_id, acao, parametros, executar_em, motivo)
    values (v_emp, v_acao, v_param_normal, (v_hoje::timestamp + v_volta) at time zone 'America/Sao_Paulo', 'volta manual ' || to_char(v_hoje, 'DD/MM'))
    on conflict (empresa_id, acao, executar_em) do update
      set parametros = excluded.parametros, motivo = excluded.motivo, status = 'pendente', tentativas = 0, erro = null, resultado = null
      where ifood_portal_tarefas.status = 'cancelada';
  else
    update ifood_portal_tarefas set status = 'cancelada', erro = 'desligado à mão antes'
     where empresa_id = v_emp and acao = v_acao and status = 'pendente'
       and executar_em > v_ini + interval '1 minute' and executar_em < (v_hoje::timestamp + time '23:29') at time zone 'America/Sao_Paulo';
  end if;
  return jsonb_build_object('ok', true);
end $function$;

-- Atalho: liga tudo do perfil Domingo ou Feriado.
-- Domingo não sai das promoções (o teste de 2 domingos acabou em 29/11; segue sair_promocoes_domingo_ate).
create or replace function public.ajustes_hoje_aplicar_perfil(p_perfil text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_emp uuid := public.get_empresa_id();
  v_cfg jsonb; k text; v_res jsonb := '[]'; v_chaves text[];
begin
  if v_emp is null then raise exception 'Sem loja'; end if;
  if public.get_papel() not in ('dono','gerente') then raise exception 'Só dono ou gerente pode mudar as configurações da loja'; end if;
  if p_perfil not in ('domingo','feriado') then raise exception 'Perfil inválido'; end if;
  select ifood_portal_robo into v_cfg from empresas where id = v_emp;
  v_chaves := array['prazo','taxa','frete_gratis','ifood_preconfig','ifood_minimo'];
  if p_perfil = 'feriado'
     or (now() at time zone 'America/Sao_Paulo')::date <= coalesce((v_cfg->>'sair_promocoes_domingo_ate')::date, date '1900-01-01') then
    v_chaves := array_append(v_chaves, 'ifood_promocoes');
  end if;
  foreach k in array v_chaves loop
    begin
      perform public.ajuste_hoje_definir(k, true, p_perfil);
      v_res := v_res || jsonb_build_object('chave', k, 'ok', true);
    exception when others then
      v_res := v_res || jsonb_build_object('chave', k, 'ok', false, 'erro', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('ok', true, 'itens', v_res);
end $function$;

-- Painel do cartão "Hoje".
create or replace function public.ajustes_hoje_painel()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare v_emp uuid := public.get_empresa_id(); v_cfg jsonb; k text; v_est jsonb := '{}';
begin
  if v_emp is null then raise exception 'Sem loja'; end if;
  select ifood_portal_robo into v_cfg from empresas where id = v_emp;
  foreach k in array array['prazo','taxa','frete_gratis','ifood_preconfig','ifood_minimo','ifood_promocoes'] loop
    v_est := v_est || jsonb_build_object(k, public._ajuste_hoje_estado(v_emp, k));
  end loop;
  return jsonb_build_object(
    'estado', v_est,
    'ifood_disponivel', coalesce((v_cfg->>'ativo')::boolean, false) and exists (select 1 from ifood_portal_conexoes where empresa_id = v_emp),
    'ifood', jsonb_build_object(
      'preconfig_domingo', v_cfg->'preconfig_domingo', 'preconfig_feriado', v_cfg->'preconfig_feriado', 'preconfig_normal', v_cfg->'preconfig_normal',
      'minimo_domingo', v_cfg->'pedido_minimo_domingo', 'minimo_feriado', v_cfg->'pedido_minimo_feriado', 'minimo_normal', v_cfg->'pedido_minimo_normal',
      'promocoes', (select coalesce(jsonb_agg(p->'nome'), '[]') from jsonb_array_elements(coalesce(v_cfg->'promocoes_pagas_loja', '[]')) p)));
end $function$;

revoke all on function public._reverter_ajustes_tipo(uuid, date, text, text) from public, anon, authenticated;
revoke all on function public._ajuste_hoje_estado(uuid, text) from public, anon, authenticated;
revoke all on function public.ajuste_hoje_definir(text, boolean, text) from public, anon;
revoke all on function public.ajustes_hoje_aplicar_perfil(text) from public, anon;
revoke all on function public.ajustes_hoje_painel() from public, anon;
grant execute on function public.ajuste_hoje_definir(text, boolean, text) to authenticated;
grant execute on function public.ajustes_hoje_aplicar_perfil(text) to authenticated;
grant execute on function public.ajustes_hoje_painel() to authenticated;
