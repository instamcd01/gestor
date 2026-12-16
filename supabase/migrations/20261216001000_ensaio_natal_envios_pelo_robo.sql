-- A fila whatsapp_envios_pendentes não tem leitor desde 01/09 (mecanismo antigo).
-- As mensagens do Ensaio de Natal passam a ser enviadas pelo robô do PC (robo-flow.mjs),
-- direto na API oficial do WhatsApp, e registradas em mensagens (aparecem na conversa do Gestor).

create or replace function public.ensaio_natal_envios()
returns jsonb language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'payload', w.payload,
           'phone_number_id', ew.phone_number_id, 'access_token', ew.access_token) order by w.created_at), '[]'::jsonb)
  from (select * from whatsapp_envios_pendentes w
         where w.enviado_em is null and w.erro is null and w.atendimento_id is null
           and w.created_at > now() - interval '23 hours'
           and exists (select 1 from ensaio_natal e where e.conversa_id = w.conversa_id)
         order by w.created_at limit 20) w
  join empresa_whatsapp ew on ew.empresa_id = w.empresa_id and ew.status <> 'desconectado';
$$;

create or replace function public.ensaio_natal_envio_ok(p_id uuid, p_wamid text, p_erro text default null)
returns void language plpgsql security definer set search_path = public as $$
declare w whatsapp_envios_pendentes%rowtype; v_txt text; v_cli uuid;
begin
  select * into w from whatsapp_envios_pendentes where id = p_id;
  if not found then return; end if;
  if p_erro is not null then
    update whatsapp_envios_pendentes set erro = left(p_erro, 500) where id = p_id;
    perform public.registrar_alerta_sistema('Ensaio de Natal: falha ao enviar WhatsApp', left(p_erro, 300));
    return;
  end if;
  update whatsapp_envios_pendentes set enviado_em = now() where id = p_id;
  v_txt := coalesce(w.payload->'text'->>'body', w.payload->'interactive'->'body'->>'text',
                    w.payload->'image'->>'caption', '[mensagem]');
  select cliente_id into v_cli from conversas where id = w.conversa_id;
  insert into mensagens (conversa_id, cliente_id, direcao, tipo, conteudo, mensagem_id_externa, midia_url, metadata)
  values (w.conversa_id, v_cli, 'outgoing', coalesce(w.payload->>'type', 'text'), v_txt, p_wamid,
          w.payload->'image'->>'link', jsonb_build_object('origem', 'ensaio_natal'))
  on conflict do nothing;
  update conversas set ultima_mensagem = left(v_txt, 200), updated_at = now() where id = w.conversa_id;
end $$;

revoke all on function public.ensaio_natal_envios() from public, anon, authenticated;
revoke all on function public.ensaio_natal_envio_ok(uuid, text, text) from public, anon, authenticated;
grant execute on function public.ensaio_natal_envios() to service_role;
grant execute on function public.ensaio_natal_envio_ok(uuid, text, text) to service_role;
