-- 17/12 (cliente da Nala): escreveu "ENSAIO" e recebeu primeiro as boas-vindas padrão da loja, depois o convite.
-- Até 23/12, 1ª mensagem que já é pedido do ensaio (ENSAIO, "foto de natal", "uma assim com meu pet"...) não recebe boas-vindas.
create or replace function public.whatsapp_atendente_boas_vindas(p_mensagem_id uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare v_cv conversas; v_p whatsapp_plantao; v_msg mensagens;
begin
  select * into v_msg from mensagens where id = p_mensagem_id;
  if not found then return null; end if;
  select * into v_cv from conversas where id = v_msg.conversa_id;
  select * into v_p from whatsapp_plantao where empresa_id = v_cv.empresa_id;
  if not found or not v_p.boas_vindas_ativa or v_p.modo = 'desligado' or coalesce(v_p.boas_vindas_texto, '') = '' then return null; end if;
  if public._whatsapp_nao_atender(v_cv.empresa_id, v_cv.telefone) is not null then return null; end if;
  if coalesce(v_cv.estado, '') = 'atendente' then return null; end if;
  if exists (select 1 from mensagens m where m.conversa_id = v_cv.id and m.id <> v_msg.id
               and m.created_at > v_msg.created_at - interval '14 days' and m.created_at <= v_msg.created_at) then return null; end if;
  if (now() at time zone 'America/Sao_Paulo')::date <= date '2026-12-23'
     and (v_msg.metadata->'whatsapp'->'errors'->0->>'code' = '131060'
          or public._ensaio_natal_pedido_texto(coalesce(v_msg.metadata->'whatsapp'->'text'->>'body', v_msg.conteudo, ''))) then
    return null;
  end if;
  return jsonb_build_object('texto', v_p.boas_vindas_texto);
end $function$;
