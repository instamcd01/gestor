-- 99Food: a loja não voltava depois de uma pausa (02/12).
--
-- Causa: a pausa da 99 é "fechada manual" (setStatus biz_status 2 / auto_switch 2) e NÃO reabre
-- sozinha no horário seguinte. A reabertura (n8n, webhook interrupcao-cancelar) roda 1 vez quando a
-- pausa acaba; se a 99 recusa, ninguém tenta de novo. Recusas vistas:
--   - "Horário de funcionamento inválido": pausa "até o fim do dia" acaba 23:59, fora do horário da 99;
--   - "calling frequency ... 60s, limit 1": o banco achou que a 1ª chamada ao n8n falhou (n8n lento
--     na virada da hora > 5 s do pg_net), reenviou e a 2ª esbarrou no limite da 99 — e ainda
--     sobrescreveu um sucesso com erro (24/11).
-- Resultado: loja fechada de 24/11 21:11 a 27/11 17:31 e de 01/12 20:45 a 02/12 11:30.
--
-- Correção:
--  1) food99_garantir_reabertura() (cron a cada minuto): interrupção da 99 cuja pausa já acabou e que
--     não foi confirmada (status 'ativa' ou 'erro') → dentro do horário da loja, manda setStatus
--     (biz_status 1, auto_switch 3) direto do banco, a cada 5 min, até a 99 dizer errno 0; aí marca
--     'finalizada'. Depois de 3 tentativas no horário sem sucesso, avisa o lojista (1 vez).
--  2) chamadas de pausa ao n8n esperam até 30 s (era o padrão de 5 s) — evita o reenvio duplicado.

alter table public.marketplace_interrupcoes
  add column if not exists reabrir_req_id bigint,
  add column if not exists reabrir_tentado_em timestamptz,
  add column if not exists reabrir_tentativas int not null default 0,
  add column if not exists reabrir_avisado_em timestamptz;

-- horário da loja (empresas.horario_funcionamento: {segunda:{aberto,abre,fecha},...}) no fuso de SP
create or replace function public.loja_dentro_do_horario(p_empresa_id uuid, p_margem_min int default 0)
returns boolean
language sql stable
set search_path to 'public'
as $$
  with agora as (select now() at time zone 'America/Sao_Paulo' t),
  dia as (
    select (array['domingo','segunda','terca','quarta','quinta','sexta','sabado'])[extract(dow from t)::int + 1] nome, t::time hora
    from agora
  )
  select coalesce((
    select (h->>'aberto')::boolean
       and dia.hora >= (h->>'abre')::time + make_interval(mins => p_margem_min)
       and dia.hora <  (h->>'fecha')::time - make_interval(mins => p_margem_min)
    from empresas e, dia, lateral (select e.horario_funcionamento -> dia.nome h) x
    where e.id = p_empresa_id
  ), false);
$$;

create or replace function public.food99_garantir_reabertura()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  c_99 constant uuid := 'e11ec855-6936-410d-a56a-635adebfe595';
  r record;
  v_resp record;
  v_errno int;
  v_msg text;
  v_token text;
  v_n int := 0;
begin
  for r in
    -- 1 linha por loja: a interrupção mais recente ainda não confirmada, cuja pausa já acabou
    select distinct on (mi.empresa_id) mi.*
      from marketplace_interrupcoes mi
      join pausas_loja p on p.id = mi.origem_pausa_id
     where mi.marketplace_id = c_99
       and mi.status in ('ativa', 'erro')
       and p.status in ('finalizada', 'cancelada')
       and coalesce(mi.fim, p.fim) > now() - interval '3 days'
       and mi.updated_at < now() - interval '2 minutes'   -- deixa o n8n terminar a 1ª tentativa
     order by mi.empresa_id, mi.inicio desc
  loop
    -- outra pausa valendo pra 99 agora? então a loja deve continuar fechada
    if exists (select 1 from pausas_loja p2
                where p2.empresa_id = r.empresa_id and p2.status = 'ativa'
                  and (p2.canais is null or c_99::text = any(p2.canais))) then
      continue;
    end if;

    -- resposta da tentativa anterior
    if r.reabrir_req_id is not null then
      select * into v_resp from net._http_response where id = r.reabrir_req_id;
      if not found then
        if r.reabrir_tentado_em > now() - interval '2 minutes' then continue; end if;  -- ainda sem resposta
        v_msg := 'sem resposta da 99';
      else
        v_errno := nullif(v_resp.content, '')::jsonb ->> 'errno';
        if v_errno = 0 then
          update marketplace_interrupcoes
             set status = 'finalizada', reabrir_req_id = null,
                 erro = 'Reaberta pelo robô em ' || to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI')
                        || ' (' || reabrir_tentativas || ' tentativa(s)). Antes: ' || coalesce(erro, '-')
           where marketplace_id = c_99 and empresa_id = r.empresa_id
             and status in ('ativa', 'erro') and coalesce(fim, inicio) <= now();
          insert into eventos_sistema (tipo_evento, tabela_origem, registro_id, dados)
          values ('99food_reabertura_robo', 'marketplace_interrupcoes', r.id,
                  jsonb_build_object('tentativas', r.reabrir_tentativas, 'resposta', v_resp.content::jsonb));
          v_n := v_n + 1;
          continue;
        end if;
        v_msg := coalesce(nullif(v_resp.content, '')::jsonb ->> 'errmsg', v_resp.error_msg, 'HTTP ' || v_resp.status_code);
      end if;
      update marketplace_interrupcoes set reabrir_req_id = null, erro = 'Reabertura: ' || v_msg where id = r.id;
    end if;

    -- nova tentativa: só no horário da loja (fora dele a 99 recusa), 1 a cada 5 min
    if not loja_dentro_do_horario(r.empresa_id, 2) then continue; end if;
    if r.reabrir_tentado_em > now() - interval '5 minutes' then continue; end if;

    select auth_token into v_token from food99_token where empresa_id = r.empresa_id;
    if v_token is null then continue; end if;

    update marketplace_interrupcoes
       set reabrir_req_id = net.http_post(
             url := 'https://openapi.99food.com/v1/shop/shop/setStatus',
             headers := '{"Content-Type": "application/json"}'::jsonb,
             body := jsonb_build_object('auth_token', v_token, 'biz_status', 1, 'auto_switch', 3),
             timeout_milliseconds := 20000),
           reabrir_tentado_em = now(),
           reabrir_tentativas = reabrir_tentativas + 1
     where id = r.id
     returning reabrir_tentativas into r.reabrir_tentativas;

    -- 3 tentativas no horário sem sucesso: avisa o lojista (1 vez)
    if r.reabrir_tentativas >= 4 and r.reabrir_avisado_em is null then
      insert into notificacoes (empresa_id, tipo, titulo, mensagem)
      values (r.empresa_id, 'marketplace_pausa_nao_enviada', 'Loja da 99 continua fechada',
              'A pausa acabou, mas a 99 não aceitou reabrir a loja (' || coalesce(v_msg, 'sem resposta')
              || '). O sistema segue tentando a cada 5 minutos; se quiser, abra pelo app da 99.');
      update marketplace_interrupcoes set reabrir_avisado_em = now() where id = r.id;
    end if;
  end loop;
  return v_n;
end;
$function$;

select cron.schedule('food99-garantir-reabertura', '* * * * *', 'select public.food99_garantir_reabertura()');

-- 2) chamadas de pausa/reabertura ao n8n: espera até 30 s (n8n lento na virada da hora)
create or replace function public.chamar_n8n_com_reenvio(p_url text, p_body jsonb, p_origem text, p_ref_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_id uuid;
  v_req bigint;
begin
  insert into public.fila_chamadas_n8n (origem, ref_id, url, body)
  values (p_origem, p_ref_id, p_url, p_body) returning id into v_id;
  v_req := net.http_post(url := p_url, headers := '{"Content-Type": "application/json"}'::jsonb, body := p_body,
                         timeout_milliseconds := case when p_origem = 'interrupcao' then 30000 else 5000 end);
  update public.fila_chamadas_n8n set net_request_id = v_req, tentativas = 1, enviado_em = now() where id = v_id;
end;
$function$;
