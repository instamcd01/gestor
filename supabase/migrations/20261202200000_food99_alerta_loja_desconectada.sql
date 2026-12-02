-- 99Food: alerta de "loja desconectada" (02/12).
--
-- A 99 marca a loja com sub_biz_status 4 = "Store Disconnected" quando o app de lojista
-- (99Food Loja / B-App) fica offline no aparelho da loja. Enquanto isso a loja fica fora do ar
-- (em 29/11 e 30/11 nem abriu às 08:00). O webhook shopStatus não diz qual loja é, então o banco
-- consulta /v1/shop/shop/detail a cada 2 min, só no horário da loja.
--
-- Regras:
--  - sub 4 há 3 min ou mais (ignora quedas rápidas) → notificação 'marketplace_loja_desconectada'
--    (push pra equipe); repete a cada 60 min enquanto continuar desconectada no horário;
--  - voltou (sub diferente de 4) depois de ter avisado → notificação 'marketplace_loja_reconectada'.

create table if not exists public.food99_loja_status (
  empresa_id uuid primary key references public.empresas(id) on delete cascade,
  biz_status int,
  sub_biz_status int,
  desde timestamptz,
  verificado_em timestamptz,
  req_id bigint,
  req_em timestamptz,
  alerta_em timestamptz,
  erro text
);
alter table public.food99_loja_status enable row level security;

create or replace function public.food99_verificar_conexao()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  r record;
  v_resp record;
  v_json jsonb;
  v_sub int;
  v_biz int;
  v_n int := 0;
begin
  insert into food99_loja_status (empresa_id)
  select t.empresa_id from food99_token t where t.empresa_id is not null
  on conflict do nothing;

  for r in
    select s.*, t.auth_token
      from food99_loja_status s
      join food99_token t on t.empresa_id = s.empresa_id
  loop
    -- 1) resposta da consulta anterior
    if r.req_id is not null then
      select * into v_resp from net._http_response where id = r.req_id;
      if found then
        begin
          v_json := nullif(v_resp.content, '')::jsonb;
        exception when others then v_json := null;
        end;
        if coalesce((v_json ->> 'errno')::int, -1) = 0 then
          v_sub := (v_json -> 'data' ->> 'sub_biz_status')::int;
          v_biz := (v_json -> 'data' ->> 'biz_status')::int;
          if r.sub_biz_status is distinct from v_sub then
            r.desde := r.req_em;
          end if;
          r.sub_biz_status := v_sub;
          r.verificado_em := now();
          r.req_id := null;
          update food99_loja_status
             set biz_status = v_biz, sub_biz_status = v_sub, desde = r.desde,
                 verificado_em = r.verificado_em, req_id = null, erro = null
           where empresa_id = r.empresa_id;
        else
          update food99_loja_status
             set req_id = null,
                 erro = coalesce(v_json ->> 'errmsg', v_resp.error_msg, 'HTTP ' || v_resp.status_code)
           where empresa_id = r.empresa_id;
          r.req_id := null;
        end if;
      elsif r.req_em < now() - interval '2 minutes' then
        update food99_loja_status set req_id = null, erro = 'sem resposta da 99' where empresa_id = r.empresa_id;
        r.req_id := null;
      end if;
    end if;

    -- 2) alertas (só no horário da loja)
    if r.sub_biz_status = 4 and r.desde <= now() - interval '3 minutes'
       and loja_dentro_do_horario(r.empresa_id, 0)
       and (r.alerta_em is null or r.alerta_em < now() - interval '60 minutes') then
      insert into notificacoes (empresa_id, tipo, titulo, mensagem)
      values (r.empresa_id, 'marketplace_loja_desconectada', 'Loja da 99 desconectada',
              'O app 99Food Loja está offline no aparelho da loja desde '
              || to_char(r.desde at time zone 'America/Sao_Paulo', 'HH24:MI')
              || ', e a 99 deixa a loja fora do ar enquanto isso. Abra o app, confira se está logado e com internet'
              || ' (e fora da economia de bateria).');
      update food99_loja_status set alerta_em = now() where empresa_id = r.empresa_id;
      v_n := v_n + 1;
    elsif r.sub_biz_status is distinct from 4 and r.verificado_em is not null and r.alerta_em is not null then
      insert into notificacoes (empresa_id, tipo, titulo, mensagem)
      values (r.empresa_id, 'marketplace_loja_reconectada', 'Loja da 99 conectada de novo',
              'O app 99Food Loja voltou a ficar online às '
              || to_char(coalesce(r.desde, now()) at time zone 'America/Sao_Paulo', 'HH24:MI') || '.');
      update food99_loja_status set alerta_em = null where empresa_id = r.empresa_id;
      v_n := v_n + 1;
    end if;

    -- 3) nova consulta: no horário da loja, a cada 2 min
    if r.req_id is null and r.auth_token is not null
       and loja_dentro_do_horario(r.empresa_id, 0)
       and (r.req_em is null or r.req_em <= now() - interval '110 seconds') then
      update food99_loja_status
         set req_id = net.http_post(
               url := 'https://openapi.99food.com/v1/shop/shop/detail',
               headers := '{"Content-Type": "application/json"}'::jsonb,
               body := jsonb_build_object('auth_token', r.auth_token),
               timeout_milliseconds := 20000),
             req_em = now()
       where empresa_id = r.empresa_id;
    end if;
  end loop;
  return v_n;
end;
$function$;

select cron.schedule('food99-verificar-conexao', '* * * * *', 'select public.food99_verificar_conexao()');
