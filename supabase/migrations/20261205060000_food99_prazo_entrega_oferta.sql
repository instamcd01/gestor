-- 99Food: pedido não chegava aos entregadores (05/12).
-- Causa: o robô de ofertas só pega pedido com prazo de entrega (entrega_prevista_fim) e a ingestão
-- da 99 (n8n) nunca gravava esse campo — a 99 manda expected_arrived_eta (Unix, segundos) e,
-- no agendado (order_timing=true), delivery_start_time/delivery_end_time.
-- Correção no banco: pra cada pedido 99 de entrega pela loja sem prazo, consulta o detalhe na 99
-- (mesmo token do sistema) e grava o prazo real. Sem resposta em 2 min: reserva de 60 min após o pedido.

create or replace function public._food99_ts(p jsonb)
returns timestamptz
language plpgsql
immutable
as $$
begin
  if p is null or jsonb_typeof(p) = 'null' then return null; end if;
  if jsonb_typeof(p) = 'number' or (p #>> '{}') ~ '^\d+$' then
    if (p #>> '{}')::bigint <= 0 then return null; end if;
    if (p #>> '{}')::bigint > 100000000000 then  -- milissegundos
      return to_timestamp((p #>> '{}')::bigint / 1000.0);
    end if;
    return to_timestamp((p #>> '{}')::bigint);
  end if;
  return (p #>> '{}')::timestamptz;
exception when others then
  return null;
end;
$$;

create or replace function public.food99_preencher_prazos()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  c_food99 constant uuid := 'e11ec855-6936-410d-a56a-635adebfe595';
  r record; v_resp record; v_req bigint; v_info jsonb; v_fim timestamptz; v_ini timestamptz;
  v_ag boolean; v_n int := 0; v_tem_resp boolean;
begin
  for r in
    select mp.id, mp.pedido_id, mp.marketplace_order_id, mp.metadata, mp.created_at, p.empresa_id,
           t.auth_token, t.expira_em
      from marketplace_pedidos mp
      join pedidos p on p.id = mp.pedido_id
      left join food99_token t on t.empresa_id = p.empresa_id
     where mp.marketplace_id = c_food99
       and mp.entrega_prevista_fim is null
       and p.deleted_at is null and p.status not in ('cancelado', 'entregue', 'concluido')
       and mp.created_at > now() - interval '6 hours'
  loop
    v_req := (r.metadata->>'food99_detalhe_req')::bigint;
    v_info := null; v_tem_resp := false;

    if v_req is null then
      if r.auth_token is not null and r.expira_em > now() + interval '30 seconds' then
        v_req := net.http_get(url := 'https://openapi.99food.com/v1/order/order/detail',
          params := jsonb_build_object('auth_token', r.auth_token, 'order_id', r.marketplace_order_id));
        update marketplace_pedidos
           set metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('food99_detalhe_req', v_req, 'food99_detalhe_em', now())
         where id = r.id;
        continue;
      end if;
    else
      select * into v_resp from net._http_response where id = v_req;
      v_tem_resp := found;
      if v_tem_resp then
        begin
          if (v_resp.content::jsonb)->>'errno' = '0' then
            v_info := (v_resp.content::jsonb)->'data';
          end if;
        exception when others then v_info := null; end;

        if v_info is not null then
          v_ag := coalesce((v_info->>'order_timing')::boolean, false);
          v_ini := _food99_ts(v_info->'delivery_start_time');
          v_fim := case when v_ag then _food99_ts(v_info->'delivery_end_time') end;
          v_fim := coalesce(v_fim, _food99_ts(v_info->'expected_arrived_eta'));
          if v_fim is not null then
            update marketplace_pedidos
               set entrega_prevista_fim = v_fim,
                   entrega_prevista_inicio = case when v_ag then v_ini else entrega_prevista_inicio end,
                   agendado = v_ag,
                   metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('prazo_origem', '99_detalhe')
             where id = r.id;
            v_n := v_n + 1;
            continue;
          end if;
        end if;
        -- resposta sem prazo ou com erro (ex.: token): tenta de novo no próximo ciclo
        if r.created_at > now() - interval '2 minutes' then
          update marketplace_pedidos set metadata = metadata - 'food99_detalhe_req' where id = r.id;
          continue;
        end if;
      end if;
    end if;

    -- reserva: sem prazo da 99 em 2 min, não deixa o pedido fora das ofertas
    -- (consulta ainda sem resposta: espera 30 s antes de desistir)
    if r.created_at < now() - interval '2 minutes'
       and (v_req is null or v_tem_resp
            or coalesce((r.metadata->>'food99_detalhe_em')::timestamptz, '-infinity') < now() - interval '30 seconds') then
      update marketplace_pedidos
         set entrega_prevista_fim = r.created_at + interval '60 minutes',
             metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('prazo_origem', 'reserva_60min')
       where id = r.id;
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;
revoke all on function public.food99_preencher_prazos() from public, anon, authenticated;

select cron.unschedule('food99-preencher-prazos') where exists (select 1 from cron.job where jobname = 'food99-preencher-prazos');
select cron.schedule('food99-preencher-prazos', '20 seconds', 'select public.food99_preencher_prazos()');
