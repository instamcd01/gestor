-- 03/12/2026: lista de modelos aprovados por loja se mantém sozinha.
-- A Meta manda 'message_template_status_update' (sem número, só a WABA em entry.id)
-- quando um modelo é aprovado/recusado/pausado. O aviso de status do pedido
-- usa empresa_whatsapp.modelos_aprovados pra decidir se manda pelo número da
-- loja (modelos próprios) ou pela Central.
-- Testado em transação desfeita: APPROVED entra na lista da loja, REJECTED sai; DP intacta.

create or replace function public.whatsapp_modelo_status_atualizar(p_empresa uuid, p_valor jsonb)
returns text
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_nome text := nullif(p_valor->>'message_template_name', '');
  v_evento text := upper(coalesce(p_valor->>'event', ''));
begin
  if v_nome is null then return 'sem_nome'; end if;
  if v_evento in ('APPROVED', 'REINSTATED', 'UNPAUSED') then
    update public.empresa_whatsapp
       set modelos_aprovados = array_append(coalesce(modelos_aprovados, '{}'), v_nome), updated_at = now()
     where empresa_id = p_empresa and not (v_nome = any(coalesce(modelos_aprovados, '{}')));
  elsif v_evento in ('REJECTED', 'DISABLED', 'PAUSED', 'PENDING_DELETION', 'DELETED') then
    update public.empresa_whatsapp
       set modelos_aprovados = array_remove(modelos_aprovados, v_nome), updated_at = now()
     where empresa_id = p_empresa and v_nome = any(coalesce(modelos_aprovados, '{}'));
  end if;
  return v_evento;
end;
$$;
revoke all on function public.whatsapp_modelo_status_atualizar(uuid, jsonb) from public, anon, authenticated;

-- Remenda whatsapp_receber_webhook (função grande) em dois pontos, sem reescrevê-la.
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_receber_webhook'::regproc);
  n := replace(d,
    $x$v_empresa := case when v_phone is null then null else public.empresa_por_phone_number_id(v_phone) end;$x$,
    $x$v_empresa := case when v_phone is not null then public.empresa_por_phone_number_id(v_phone)
        -- 03/12: aviso de modelo (aprovado/recusado) não traz número, só a conta (WABA) em entry.id
        when v_campo = 'message_template_status_update' then
          (select ew.empresa_id from public.empresa_whatsapp ew where ew.waba_id = v_entry->>'id' and ew.status <> 'desconectado' limit 1)
        else null end;$x$);
  if n = d then raise exception 'trecho 1 nao encontrado'; end if;
  d := n;
  n := replace(d,
    $x$        update public.whatsapp_webhook_eventos set resultado = 'loja_nao_conectada' where id = v_evento;
        continue;
      end if;
$x$,
    $x$        update public.whatsapp_webhook_eventos set resultado = 'loja_nao_conectada' where id = v_evento;
        continue;
      end if;

      -- 03/12: a lista de modelos aprovados da loja se mantém sozinha (o aviso de status usa ela)
      if v_campo = 'message_template_status_update' then
        update public.whatsapp_webhook_eventos
           set resultado = 'modelo:' || public.whatsapp_modelo_status_atualizar(v_empresa, v_valor)
         where id = v_evento;
        continue;
      end if;
$x$);
  if n = d then raise exception 'trecho 2 nao encontrado'; end if;
  execute n;
end
$do$;
