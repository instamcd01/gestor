-- Ensaio de Natal: vigia (16/12). Se o robô do PC parar, a fila do WhatsApp (n8n) travar ou a foto do
-- cliente não for baixada, ninguém sabia. A cada 5 min confere e avisa o Lucas: push no Gestor sempre e
-- WhatsApp no pessoal dele quando a janela de 24 h estiver aberta (o alerta sai do próprio número da loja,
-- então fora da janela a Meta recusa). Cada problema avisa no máximo 1x por hora. Silêncio das 23h às 7h.

create table if not exists public.ensaio_natal_vigia (
  chave text primary key,
  em timestamptz not null default now()
);
alter table public.ensaio_natal_vigia enable row level security;
revoke all on public.ensaio_natal_vigia from anon, authenticated;

-- Batimento do robô: ele chama ensaio_natal_proximo a cada ~10 s quando está ocioso.
create or replace function public.ensaio_natal_proximo()
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  insert into ensaio_natal_vigia (chave, em) values ('robo_visto', now())
    on conflict (chave) do update set em = excluded.em;
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and updated_at < now() - interval '15 minutes' and tentativas < 3;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and ((tipo <> 'pacote' and coalesce(cena, '') <> 'tutor') or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
   order by (tipo = 'gratis'), updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64);
end $function$;

create or replace function public.ensaio_natal_vigiar()
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_tel constant text := '5521998877477';  -- WhatsApp pessoal do Lucas
  v_robo timestamptz;
  v_prob jsonb := '[]'::jsonb;
  v_p jsonb;
  v_n int;
  v_txt text;
  v_hora int := extract(hour from now() at time zone 'America/Sao_Paulo');
  v_emp uuid;
  v_conv uuid;
  v_enviados int := 0;
begin
  if now() > timestamptz '2026-12-31 23:59:00-03' then return jsonb_build_object('ok', true, 'fim', true); end if;
  select em into v_robo from ensaio_natal_vigia where chave = 'robo_visto';

  -- 1) Robô parado com trabalho esperando (foto pronta, Pix pra criar ou Pix pra conferir).
  select count(*) into v_n from ensaio_natal
   where (status = 'na_fila' and foto_b64 is not null)
      or (status = 'aguardando_pix' and updated_at > now() - interval '1 day')
      or (status = 'aguardando_pagamento' and updated_at > now() - interval '2 hours');
  if v_n > 0 and coalesce(v_robo, '-infinity') < now() - interval '5 minutes'
     and not exists (select 1 from ensaio_natal where status = 'gerando' and updated_at > now() - interval '20 minutes') then
    v_prob := v_prob || jsonb_build_object('chave', 'robo_parado',
      'txt', 'Robô do ensaio PARADO (visto por último ' || coalesce(to_char(v_robo at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'), 'nunca') ||
             ') e ' || v_n || ' pedido(s) esperando. Ligar no PC: node ensaio-natal/robo-flow.mjs (pasta gestor-conteudo-social).');
  end if;

  -- 2) Robô ligado mas a fila não anda (ex.: Flow deslogado ou travado).
  select count(*) into v_n from ensaio_natal
   where status = 'na_fila' and foto_b64 is not null and foto_b64_media = foto_media_id and updated_at < now() - interval '10 minutes';
  if v_n > 0 and coalesce(v_robo, '-infinity') >= now() - interval '5 minutes' then
    v_prob := v_prob || jsonb_build_object('chave', 'fila_parada',
      'txt', v_n || ' foto(s) do ensaio na fila há mais de 10 min com o robô ligado. Conferir o robô/Flow no PC (pode estar deslogado).');
  end if;

  -- 3) Foto do cliente chegou mas não foi baixada (workflow n8n do ensaio parado).
  select count(*) into v_n from ensaio_natal
   where status in ('na_fila', 'aguardando_tutor') and foto_media_id is not null
     and (foto_b64 is null or foto_b64_media is distinct from foto_media_id)
     and coalesce(foto_em, updated_at) < now() - interval '10 minutes';
  if v_n > 0 then
    v_prob := v_prob || jsonb_build_object('chave', 'foto_nao_baixada',
      'txt', v_n || ' foto(s) de cliente não baixada(s) há mais de 10 min. Conferir o workflow n8n "Ensaio de Natal - fotos e envios do WhatsApp".');
  end if;

  -- 4) Mensagens do ensaio paradas na fila de envio (mesmo workflow n8n).
  select count(*) into v_n from whatsapp_envios_pendentes w
   where w.enviado_em is null and w.erro is null and w.atendimento_id is null
     and w.enviar_apos < now() - interval '5 minutes' and w.created_at > now() - interval '23 hours'
     and exists (select 1 from ensaio_natal e where e.conversa_id = w.conversa_id);
  if v_n > 0 then
    v_prob := v_prob || jsonb_build_object('chave', 'envio_parado',
      'txt', v_n || ' mensagem(ns) do ensaio sem sair há mais de 5 min. Conferir o workflow n8n "Ensaio de Natal - fotos e envios do WhatsApp".');
  end if;

  -- 5) Cliente PAGOU e não recebeu em 30 min (fora os que ainda devem mandar a foto).
  select count(*) into v_n from ensaio_natal
   where pago_em is not null and pago_em < now() - interval '30 minutes'
     and status not in ('enviado', 'entregue', 'aguardando_foto', 'aguardando_nome', 'aguardando_tutor', 'escolhendo_pet', 'recusado');
  if v_n > 0 then
    v_prob := v_prob || jsonb_build_object('chave', 'pago_parado',
      'txt', '💰 ' || v_n || ' ensaio(s) PAGO(S) sem entrega há mais de 30 min. Cliente pagou: resolver já.');
  end if;

  if jsonb_array_length(v_prob) = 0 or v_hora >= 23 or v_hora < 7 then
    return jsonb_build_object('ok', true, 'problemas', v_prob, 'avisados', 0);
  end if;

  select e.empresa_id, e.conversa_id into v_emp, v_conv from ensaio_natal e
   where e.telefone = v_tel and e.conversa_id is not null order by e.updated_at desc limit 1;

  for v_p in select * from jsonb_array_elements(v_prob) loop
    -- no máximo 1 aviso por hora por problema
    insert into ensaio_natal_vigia (chave, em) values ('aviso_' || (v_p->>'chave'), now())
      on conflict (chave) do update set em = excluded.em
      where ensaio_natal_vigia.em < now() - interval '60 minutes';
    get diagnostics v_n = row_count;
    if v_n = 0 then continue; end if;
    v_txt := v_p->>'txt';
    perform registrar_alerta_sistema('🎄 Ensaio de Natal: atenção', v_txt);
    if v_conv is not null and exists (select 1 from mensagens m where m.conversa_id = v_conv and m.direcao = 'incoming'
                                       and m.created_at > now() - interval '23 hours') then
      perform _ensaio_natal_enviar(v_emp, v_conv, v_tel, _ensaio_natal_texto('⚠️ ' || v_txt));
    end if;
    v_enviados := v_enviados + 1;
  end loop;
  return jsonb_build_object('ok', true, 'problemas', v_prob, 'avisados', v_enviados);
end $function$;

revoke all on function public.ensaio_natal_vigiar() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname = 'ensaio-natal-vigia';
select cron.schedule('ensaio-natal-vigia', '*/5 * * * *', $$select public.ensaio_natal_vigiar()$$);
