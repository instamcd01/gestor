-- Alerta (push pro dono, tipo erro_sistema) quando a Meta recusa mensagens da
-- loja por problema DA CONTA — não por problema de um cliente.
--
-- Caso real 01/12/2026: cobrança mensal da Meta falhou (erro 131042 "Business
-- eligibility payment issue"); a Meta aceitava o envio ("accepted") e 2 s depois
-- mandava o recibo "failed". Avisos de pedido, ofertas pros entregadores e
-- campanhas pararam das 08h às 13h+ sem ninguém perceber (Isabele #11406).
--
-- O push sai pela tabela notificacoes (trigger notificar_push_notificacao →
-- n8n → FCM), que NÃO depende do WhatsApp — funciona com a conta bloqueada.
--
-- Erros por cliente (131026 número sem WhatsApp, 131047 janela fechada,
-- 131049 limite de marketing por pessoa, 131052 mídia, 130472 experimento,
-- 131056 par) são normais e NÃO alertam.

create or replace function public.alertar_falha_conta_whatsapp()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_st jsonb;
  v_er jsonb;
  v_code int;
  v_titulo text;
  v_msg text;
  v_link text;
  v_falhas int;
begin
  if new.empresa_id is null or jsonb_typeof(new.payload->'value'->'statuses') <> 'array' then
    return new;
  end if;

  for v_st in select * from jsonb_array_elements(new.payload->'value'->'statuses') loop
    continue when v_st->>'status' <> 'failed';
    for v_er in select * from jsonb_array_elements(coalesce(v_st->'errors', '[]'::jsonb)) loop
      v_code := nullif(v_er->>'code', '')::int;
      v_titulo := case
        when v_code = 131042 then '⚠️ WhatsApp da loja parado: pagamento pendente na Meta'
        when v_code = 131031 then '⚠️ WhatsApp da loja bloqueado pela Meta'
        when v_code = 368 then '⚠️ WhatsApp da loja bloqueado temporariamente (política da Meta)'
        when v_code in (131048, 130429) then '⚠️ WhatsApp da loja: limite de envio atingido'
        when v_code in (132000, 132001, 132005, 132007, 132012, 132015, 132016, 132018, 132068, 132069)
          then '⚠️ WhatsApp: modelo de mensagem com problema'
        else null end;
      continue when v_titulo is null;

      -- no máximo 1 alerta igual a cada 2 h por loja
      continue when exists (
        select 1 from notificacoes n
        where n.empresa_id = new.empresa_id and n.tipo = 'erro_sistema'
          and n.titulo = v_titulo and n.created_at > now() - interval '2 hours');

      v_link := coalesce(v_er->>'href', '');
      select count(*) into v_falhas
      from whatsapp_webhook_eventos w,
           lateral jsonb_array_elements(coalesce(w.payload->'value'->'statuses', '[]'::jsonb)) s,
           lateral jsonb_array_elements(coalesce(s->'errors', '[]'::jsonb)) e
      where w.empresa_id = new.empresa_id and w.recebido_em > now() - interval '2 hours'
        and s->>'status' = 'failed' and e->>'code' = v_code::text;

      v_msg := case
        when v_code = 131042 then
          'A Meta está recusando as mensagens da loja porque há uma fatura não paga. '
          || 'Não estão saindo: avisos de pedido, ofertas pros entregadores e campanhas '
          || '(a atendente respondendo cliente continua funcionando). Quite em Meta Business › '
          || 'Faturamento e pagamentos e confira o cartão.'
        when v_code = 132018 then
          'Um modelo foi recusado por erro nos dados (ex.: quebra de linha numa variável). '
          || 'Os avisos que usam esse modelo não estão saindo.'
        when v_code between 132000 and 132069 then
          'Um modelo de mensagem foi pausado, desativado ou não existe mais na Meta. '
          || 'Os avisos que usam esse modelo não estão saindo. Confira no Gerenciador do WhatsApp.'
        else
          'A Meta está recusando as mensagens da loja. Avisos de pedido, ofertas pros entregadores '
          || 'e campanhas podem não estar saindo. Confira no Gerenciador do WhatsApp.'
        end
        || ' (' || v_falhas || ' recusada(s) nas últimas 2 h · erro ' || v_code || ': '
        || coalesce(v_er->>'title', '') || ')'
        || case when v_link <> '' then ' ' || v_link else '' end;

      insert into notificacoes (empresa_id, tipo, titulo, mensagem)
      values (new.empresa_id, 'erro_sistema', v_titulo, left(v_msg, 700));
    end loop;
  end loop;

  return new;
exception when others then
  -- alerta nunca pode derrubar o recebimento do webhook
  raise warning 'alertar_falha_conta_whatsapp: %', sqlerrm;
  return new;
end
$function$;

drop trigger if exists trg_alertar_falha_conta_whatsapp on public.whatsapp_webhook_eventos;
create trigger trg_alertar_falha_conta_whatsapp
  after insert on public.whatsapp_webhook_eventos
  for each row execute function public.alertar_falha_conta_whatsapp();
