-- Ensaio: reenvia só quando a requisição nem chegou na Meta (erro de rede), até 3x. O erro #131000 NÃO reenvia: a Meta às vezes entrega mesmo respondendo 500 (gerou duplicadas no teste de 15/12).
alter table public.whatsapp_envios_pendentes add column if not exists tentativas int not null default 0;

create or replace function public.ensaio_natal_envio_ok(p_id uuid, p_wamid text, p_erro text default null)
returns void language plpgsql security definer set search_path = public as $function$
declare w whatsapp_envios_pendentes%rowtype; v_txt text; v_cli uuid;
begin
  select * into w from whatsapp_envios_pendentes where id = p_id;
  if not found then return; end if;
  if p_erro is not null then
    if (p_erro ~ 'ECONNREFUSED|ENOTFOUND|ECONNRESET|ETIMEDOUT') and w.tentativas < 3 then
      update whatsapp_envios_pendentes set tentativas = tentativas + 1,
        enviar_apos = now() + make_interval(secs => 30 * (w.tentativas + 1)) where id = p_id;
      return;
    end if;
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
end $function$;
