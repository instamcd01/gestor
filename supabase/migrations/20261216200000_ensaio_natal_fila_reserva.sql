-- 16/12: Jonathan recebeu o convite do Ensaio 2x e o "Tudo bem!" 4x (Ana, o convite 2x).
-- Causa: ensaio_natal_envios() só LIA a fila; o n8n chama a cada 15 s e, com o n8n lento
-- (30–90 s por execução), 2 a 4 execuções pegaram a mesma linha e mandaram.
-- Agora a leitura RESERVA a linha (reservado_em) numa única instrução com SKIP LOCKED:
-- só uma execução leva cada mensagem. Reserva que não virou envio em 10 min volta pra fila
-- (o vigia já avisa aos 5 min de mensagem parada).

alter table public.whatsapp_envios_pendentes add column if not exists reservado_em timestamptz;

create or replace function public.ensaio_natal_envios()
returns jsonb language plpgsql security definer set search_path = public as $function$
declare v jsonb;
begin
  with alvo as (
    select w.id from whatsapp_envios_pendentes w
     where w.enviado_em is null and w.erro is null and w.atendimento_id is null
       and w.enviar_apos <= now() and w.created_at > now() - interval '23 hours'
       and (w.reservado_em is null or w.reservado_em < now() - interval '10 minutes')
       and exists (select 1 from ensaio_natal e where e.conversa_id = w.conversa_id)
       and exists (select 1 from empresa_whatsapp ew
                    where ew.empresa_id = w.empresa_id and ew.status <> 'desconectado')
     order by w.created_at limit 20
     for update of w skip locked
  ), reservadas as (
    update whatsapp_envios_pendentes w set reservado_em = now()
      from alvo where w.id = alvo.id
    returning w.id, w.payload, w.empresa_id, w.created_at
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'payload', r.payload,
           'phone_number_id', ew.phone_number_id) order by r.created_at), '[]'::jsonb)
    into v
    from reservadas r
    join empresa_whatsapp ew on ew.empresa_id = r.empresa_id and ew.status <> 'desconectado';
  return v;
end $function$;

-- Reenvio por erro de rede: solta a reserva pra linha voltar à fila no horário marcado.
create or replace function public.ensaio_natal_envio_ok(p_id uuid, p_wamid text, p_erro text default null)
returns void language plpgsql security definer set search_path = public as $function$
declare w whatsapp_envios_pendentes%rowtype; v_txt text; v_cli uuid;
begin
  select * into w from whatsapp_envios_pendentes where id = p_id;
  if not found then return; end if;
  if w.enviado_em is not null then return; end if; -- já confirmado: não registra de novo
  if p_erro is not null then
    if (p_erro ~ 'ECONNREFUSED|ENOTFOUND|ECONNRESET|ETIMEDOUT') and w.tentativas < 3 then
      update whatsapp_envios_pendentes set tentativas = tentativas + 1, reservado_em = null,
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
