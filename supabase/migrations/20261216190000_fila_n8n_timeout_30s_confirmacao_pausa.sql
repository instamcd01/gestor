-- 16/12: n8n lento (30–90 s por execução) fazia a fila do banco dar timeout em 5 s,
-- reenviar (mais carga) e avisar "Pausa não chegou ao marketplace" quando a pausa
-- tinha chegado (iFood/99 fechados às 17:11 da pausa das 17:08).
-- 1) Espera até 30 s por resposta, na 1ª chamada e nos reenvios.
-- 2) Pausa (interrupcao-criar): se o n8n já confirmou (gravou id_externo), conta como entregue.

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
                         timeout_milliseconds := 30000);
  update public.fila_chamadas_n8n set net_request_id = v_req, tentativas = 1, enviado_em = now() where id = v_id;
end;
$function$;

create or replace function public.reenviar_chamadas_n8n_falhas()
 returns integer
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  r record;
  n int := 0;
  v_msg text;
  v_finalizar boolean;
begin
  update public.fila_chamadas_n8n f set status = 'ok'
    from net._http_response h
   where f.status = 'enviada' and h.id = f.net_request_id
     and not h.timed_out and h.error_msg is null and h.status_code between 200 and 299;

  -- Pausa: o n8n grava id_externo quando o marketplace aceitou; vale como entregue
  -- mesmo que a resposta HTTP tenha estourado o tempo.
  update public.fila_chamadas_n8n f set status = 'ok'
   where f.status = 'enviada' and f.origem = 'interrupcao' and f.url like '%/interrupcao-criar'
     and exists (select 1 from public.marketplace_interrupcoes mi
                  where mi.id = f.ref_id and mi.id_externo is not null);

  for r in
    select f.*, (h.id is not null and (h.timed_out or h.error_msg is not null or h.status_code not between 200 and 299)) falhou_agora,
           coalesce(h.status_code::text, h.error_msg, case when h.timed_out then 'timeout' end) motivo
      from public.fila_chamadas_n8n f
      left join net._http_response h on h.id = f.net_request_id
     where f.status = 'enviada'
  loop
    if r.origem = 'status_pedido' and r.body->>'status_novo' is distinct from
         (select status from public.pedidos where id = r.ref_id) then
      update public.fila_chamadas_n8n set status = 'superada',
             erro = 'Pedido já mudou de status; esta chamada não é mais necessária.'
       where id = r.id and (r.falhou_agora or r.created_at < now() - interval '15 minutes');
      continue;
    end if;
    if r.falhou_agora and r.tentativas < 5 and r.created_at > now() - interval '15 minutes'
       and r.enviado_em < now() - make_interval(secs => 20 * power(2, r.tentativas - 1)) then
      update public.fila_chamadas_n8n
         set net_request_id = net.http_post(url := r.url, headers := '{"Content-Type": "application/json"}'::jsonb,
                                            body := r.body, timeout_milliseconds := 30000),
             tentativas = tentativas + 1, enviado_em = now()
       where id = r.id;
      n := n + 1;
    elsif (r.falhou_agora and r.tentativas >= 5) or r.created_at < now() - interval '15 minutes' then
      v_msg := 'Não chegou ao marketplace depois de ' || r.tentativas || ' tentativa(s) (' || coalesce(r.motivo, 'sem resposta') || ').';
      update public.fila_chamadas_n8n set status = 'falhou', erro = v_msg where id = r.id;
      if r.origem = 'separacao_status' then
        v_finalizar := r.url like '%separacao-finalizar';
        -- Finalizar: volta pra 'separando' (botão Finalizar reaparece).
        -- Iniciar: volta pra antes do início (botão Iniciar reaparece).
        -- Nenhuma das duas voltas dispara chamada nova (o gatilho ignora).
        update public.marketplace_pedidos
           set separacao_erro = case when v_finalizar
                                     then 'A finalização não chegou ao iFood. Finalize de novo. ' || v_msg
                                     else 'O início da separação não chegou ao iFood. Toque em Iniciar de novo. ' || v_msg end,
               separacao_status = case when v_finalizar then 'separando' else null end
         where id = r.ref_id
           and separacao_status = case when v_finalizar then 'finalizada' else 'separando' end;
      elsif r.origem = 'codigo_confirmacao' then
        update public.pedidos set codigo_confirmacao_status = 'invalido',
               codigo_confirmacao_erro = 'O código não chegou ao iFood. Tente de novo. ' || v_msg
         where id = r.ref_id and coalesce(codigo_confirmacao_status, 'pendente') = 'pendente';
      elsif r.origem = 'interrupcao' then
        update public.marketplace_interrupcoes set status = 'erro', erro = v_msg where id = r.ref_id and status in ('pendente','ativa');
        insert into public.notificacoes (empresa_id, tipo, titulo, mensagem)
        values ((r.body->>'empresa_id')::uuid, 'marketplace_pausa_nao_enviada', 'Pausa não chegou ao marketplace',
                'A pausa (ou a reabertura) da loja não chegou a ' || coalesce((select nome from marketplaces where id = (r.body->>'marketplace_id')::uuid), 'um marketplace') || '. Confira no portal do marketplace. ' || v_msg);
      elsif r.origem = 'status_pedido' then
        insert into public.notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
        values ((r.body->>'empresa_id')::uuid, 'marketplace_status_nao_enviado',
                'Status não chegou ao iFood',
                'O pedido mudou para "' || coalesce(r.body->>'status_novo','?') || '" no Gestor, mas o iFood não recebeu. Faça a mudança de novo. ' || v_msg,
                'pedido', r.ref_id);
      end if;
    end if;
  end loop;
  return n;
end;
$function$;

-- Limpa o erro falso das 2 interrupções da pausa de 16/12 17:08 (chegaram ao iFood e à 99).
update public.marketplace_interrupcoes
   set erro = null
 where origem_pausa_id = '0d39c0c3-eb63-4b02-9c83-be82ec6c66f5'
   and status = 'ativa' and id_externo is not null;
