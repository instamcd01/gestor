-- Ensaio de Natal PAGO (avulsa R$ 9,90 / pacote 3 fotos R$ 19,90), decisões do Lucas 15/12.
-- Oferta vai ~1 min depois da foto grátis (botões). Pix: o robô do PC cria no Mercado Pago com o token da loja
-- (empresa_mercadopago) e confere o pagamento; pacote pede a foto do tutor; robô gera os estilos e entrega
-- com a moldura paga (só assinatura à mão). Enquanto em teste, a oferta só vai pros números de _ensaio_natal_oferta_liberada.

alter table public.ensaio_natal drop constraint if exists ensaio_natal_status_check;
alter table public.ensaio_natal add constraint ensaio_natal_status_check check (status = any (array[
  'convidado','aguardando_foto','aguardando_nome','na_fila','gerando','enviado','erro','recusado',
  'aguardando_pix','aguardando_pagamento','aguardando_tutor']));
alter table public.ensaio_natal
  add column if not exists valor numeric(10,2),
  add column if not exists mp_payment_id text,
  add column if not exists pix_qr text,
  add column if not exists pago_em timestamptz,
  add column if not exists tutor_media_id text,
  add column if not exists tutor_b64 text,
  add column if not exists tutor_b64_media text,
  add column if not exists resultados jsonb;
alter table public.whatsapp_envios_pendentes add column if not exists enviar_apos timestamptz not null default now();

-- ordem garantida (várias mensagens na mesma transação) e envio atrasado opcional
create or replace function public._ensaio_natal_enviar(p_empresa uuid, p_conversa uuid, p_tel text, p_msg jsonb, p_atraso_seg int default 0)
returns void language sql security definer set search_path = public as $$
  insert into whatsapp_envios_pendentes (empresa_id, conversa_id, payload, created_at, enviar_apos)
  values (p_empresa, p_conversa, jsonb_build_object('messaging_product', 'whatsapp', 'to', p_tel) || p_msg,
          clock_timestamp(), clock_timestamp() + make_interval(secs => p_atraso_seg));
$$;
drop function if exists public._ensaio_natal_enviar(uuid, uuid, text, jsonb);

create or replace function public.ensaio_natal_envios()
returns jsonb language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'payload', w.payload,
           'phone_number_id', ew.phone_number_id) order by w.created_at), '[]'::jsonb)
  from (select * from whatsapp_envios_pendentes w
         where w.enviado_em is null and w.erro is null and w.atendimento_id is null
           and w.enviar_apos <= now() and w.created_at > now() - interval '23 hours'
           and exists (select 1 from ensaio_natal e where e.conversa_id = w.conversa_id)
         order by w.created_at limit 20) w
  join empresa_whatsapp ew on ew.empresa_id = w.empresa_id and ew.status <> 'desconectado';
$$;

-- TESTE: só o número do Lucas recebe a oferta. Pra liberar pra todos: return true.
create or replace function public._ensaio_natal_oferta_liberada(p_tel text)
returns boolean language sql immutable as $$ select right(p_tel, 9) = '998877477' $$;

create or replace function public._ensaio_natal_oferta(p_pet text)
returns jsonb language sql immutable as $$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object('type', 'button',
    'body', jsonb_build_object('text',
      'Gostou? 😍 Dá pra fazer mais retratos ' || coalesce('d(o/a) *' || p_pet || '*', 'do seu pet') ||
      E', agora *sem a marca da loja* (só uma assinatura discreta no cantinho):\n\n' ||
      E'📸 *Pacote com 3 fotos* — R$ 19,90\n• num cenário especial de Natal\n• *com você* (é só mandar uma foto sua)\n• *com o Papai Noel*\n\n' ||
      E'Ou *1 foto avulsa* (cenário especial) por R$ 9,90.'),
    'action', jsonb_build_object('buttons', jsonb_build_array(
      jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_pacote', 'title', 'Pacote · R$ 19,90')),
      jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_avulsa', 'title', '1 foto · R$ 9,90')),
      jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_nao_paga', 'title', 'Não, obrigado'))))));
$$;

-- grátis concluída → manda a foto e, ~1 min depois, a oferta paga
create or replace function public.ensaio_natal_concluir(p_id uuid, p_path text, p_link text, p_erro text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('Ensaio de Natal falhou',
        'Não consegui gerar a foto de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || '): ' || left(p_erro, 200));
    end if;
    return jsonb_build_object('ok', true, 'status', 'erro');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_path, gerado_em = now(), enviado_em = now(), erro = null, updated_at = now()
   where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
    'image', jsonb_build_object('link', p_link, 'caption',
      '🎄 Feliz Natal, ' || coalesce(v.pet_nome, '') || E'! Presente da Delivery Pet 🦊🧡\n\nSe postar, marca a gente: *@deliverypetrj* 📸')));
  if v.tipo = 'gratis' and now() < timestamptz '2026-12-23 23:59:00-03' and _ensaio_natal_oferta_liberada(v.telefone) then
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_oferta(v.pet_nome), 60);
  end if;
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $$;

-- respostas da parte paga (botões da oferta e foto do tutor)
create or replace function public._ensaio_natal_paga_interceptar(p_conversa uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_cv conversas%rowtype; v_m mensagens%rowtype; v_tel text; v_botao text;
        g ensaio_natal%rowtype; p ensaio_natal%rowtype; v_tipo text; v_valor numeric;
begin
  select * into v_cv from conversas where id = p_conversa;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming' order by created_at desc limit 1;
  if not found then return null; end if;
  v_tel := regexp_replace(coalesce(v_cv.telefone, ''), '\D', '', 'g');
  v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id', v_m.metadata->'whatsapp'->'button'->>'payload');

  if v_botao in ('ensaio_pacote', 'ensaio_avulsa') then
    v_tipo := case v_botao when 'ensaio_pacote' then 'pacote' else 'avulsa' end;
    v_valor := case v_tipo when 'pacote' then 19.90 else 9.90 end;
    select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and tipo <> 'gratis' and status in ('aguardando_pix', 'aguardando_pagamento') order by updated_at desc limit 1;
    if found then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Já te mandei o Pix logo acima 👆 Assim que cair, eu te aviso!'));
      return 'ensaio_natal';
    end if;
    select * into g from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and tipo = 'gratis' limit 1;
    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, valor, pet_nome,
                              foto_media_id, foto_mensagem_id, foto_b64, foto_b64_media)
    values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, v_tipo, 'aguardando_pix', v_valor, g.pet_nome,
            g.foto_media_id, g.foto_mensagem_id, g.foto_b64, g.foto_b64_media);
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
      'Oba! 🎉 Vou gerar o Pix de *R$ ' || replace(to_char(v_valor, 'FM990.00'), '.', ',') || '* pra você, só um instante…'));
    return 'ensaio_natal';
  end if;

  if v_botao = 'ensaio_nao_paga' then
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Tranquilo! Feliz Natal pra vocês 🎄🐾'));
    return 'ensaio_natal';
  end if;

  select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
     and tipo = 'pacote' and status = 'aguardando_tutor' order by updated_at desc limit 1;
  if found then
    declare v_img mensagens%rowtype;
    begin
      select * into v_img from mensagens where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image'
         and created_at >= p.updated_at - interval '5 seconds' order by created_at desc limit 1;
      if found then
        update ensaio_natal set tutor_media_id = v_img.metadata->'whatsapp'->'image'->>'id', status = 'na_fila', updated_at = now()
         where id = p.id;
        perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
          'Recebi! 📸 Em alguns minutos te mando as 3 fotos d(o/a) *' || coalesce(p.pet_nome, 'seu pet') || '* 🎄'));
        return 'ensaio_natal';
      end if;
    end;
  end if;
  return null;
exception when others then
  raise warning 'ensaio_natal paga interceptar: %', sqlerrm;
  return null;
end $$;

-- o atendente chama _ensaio_natal_interceptar: vira paga → grátis
alter function public._ensaio_natal_interceptar(uuid) rename to _ensaio_natal_interceptar_gratis;
create or replace function public._ensaio_natal_interceptar(p_conversa uuid)
returns text language sql security definer set search_path = public as $$
  select coalesce(public._ensaio_natal_paga_interceptar(p_conversa), public._ensaio_natal_interceptar_gratis(p_conversa));
$$;

-- conversa pausada: deixa passar respostas do ensaio nas 24 h seguintes
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_receber_webhook'::regproc);
  n := replace(d, $a$and en.status in ('convidado', 'aguardando_foto', 'aguardando_nome'))));$a$,
    $b$and (en.status in ('convidado', 'aguardando_foto', 'aguardando_nome', 'aguardando_tutor', 'aguardando_pix', 'aguardando_pagamento')
                                          or en.updated_at > now() - interval '24 hours'))));$b$);
  if n = d then raise exception 'webhook: trecho não encontrado'; end if;
  execute n;
end $$;

-- n8n baixa também a foto do tutor (mesma função de salvar decide o campo)
create or replace function public.ensaio_natal_fotos_baixar()
returns table (id uuid, foto_media_id text) language sql security definer set search_path = public as $$
  (select e.id, e.foto_media_id from ensaio_natal e
    where e.foto_media_id is not null and e.foto_b64_media is distinct from e.foto_media_id
      and e.status in ('aguardando_nome', 'na_fila') and e.updated_at > now() - interval '2 days')
  union all
  (select e.id, e.tutor_media_id from ensaio_natal e
    where e.tutor_media_id is not null and e.tutor_b64_media is distinct from e.tutor_media_id
      and e.status = 'na_fila' and e.updated_at > now() - interval '2 days')
  limit 5;
$$;
create or replace function public.ensaio_natal_foto_salvar(p_id uuid, p_media text, p_b64 text)
returns void language sql security definer set search_path = public as $$
  update ensaio_natal set tutor_b64 = p_b64, tutor_b64_media = p_media where id = p_id and tutor_media_id = p_media;
  update ensaio_natal set foto_b64 = p_b64, foto_b64_media = p_media where id = p_id and foto_media_id = p_media
     and tutor_media_id is distinct from p_media;
$$;

-- grátis: só tipo gratis (a paga tem a própria fila)
create or replace function public.ensaio_natal_proximo()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype;
begin
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and updated_at < now() - interval '15 minutes' and tentativas < 3;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and (tipo <> 'pacote' or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
   order by (tipo = 'gratis'), updated_at limit 1 for update skip locked;   -- paga primeiro
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64);
end $$;

-- paga concluída: manda as fotos e o agradecimento
create or replace function public.ensaio_natal_concluir_pago(p_id uuid, p_paths text[], p_links text[], p_erro text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype; i int;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found or v.tipo = 'gratis' then return jsonb_build_object('ok', false); end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('Ensaio de Natal PAGO falhou (cliente pagou!)',
        'Não consegui gerar as fotos de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || '): ' || left(p_erro, 200));
    end if;
    return jsonb_build_object('ok', true, 'status', 'erro');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_paths[1], resultados = to_jsonb(p_paths),
         gerado_em = now(), enviado_em = now(), erro = null, updated_at = now() where id = p_id;
  for i in 1 .. coalesce(array_length(p_links, 1), 0) loop
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', p_links[i])));
  end loop;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    '🎄 Prontinho! Feliz Natal pra você e pr(o/a) *' || coalesce(v.pet_nome, 'seu pet') || E'*!\n\nObrigado por fazer o ensaio com a Delivery Pet 🧡'), 5);
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $$;

-- Pix: o robô cria (token da loja no Mercado Pago) e confere
create or replace function public.ensaio_natal_pix_a_criar()
returns jsonb language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'valor', e.valor, 'tipo', e.tipo, 'pet_nome', e.pet_nome,
           'telefone', e.telefone, 'mp_token', mp.access_token)), '[]'::jsonb)
  from ensaio_natal e join empresa_mercadopago mp on mp.empresa_id = e.empresa_id
  where e.status = 'aguardando_pix' and e.updated_at > now() - interval '1 day';
$$;

create or replace function public.ensaio_natal_pix_criado(p_id uuid, p_payment text, p_qr text, p_erro text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and status = 'aguardando_pix' for update;
  if not found then return; end if;
  if p_erro is not null then
    update ensaio_natal set status = 'erro', erro = left(p_erro, 500), updated_at = now() where id = p_id;
    perform registrar_alerta_sistema('Ensaio de Natal: falha ao gerar Pix', right(v.telefone, 4) || ': ' || left(p_erro, 250));
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
      'Opa, tive um probleminha pra gerar o Pix 😅 Já avisei a loja e a gente te chama rapidinho!'));
    return;
  end if;
  update ensaio_natal set status = 'aguardando_pagamento', mp_payment_id = p_payment, pix_qr = p_qr, updated_at = now() where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    'Aqui está o Pix de *R$ ' || replace(to_char(v.valor, 'FM990.00'), '.', ',') ||
    E'* 👇\n\nÉ só copiar o código da próxima mensagem e colar no app do seu banco (Pix copia e cola). Assim que cair, eu te aviso!'));
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(p_qr));
end $$;

create or replace function public.ensaio_natal_pagamentos_a_conferir()
returns jsonb language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'mp_payment_id', e.mp_payment_id, 'mp_token', mp.access_token)), '[]'::jsonb)
  from ensaio_natal e join empresa_mercadopago mp on mp.empresa_id = e.empresa_id
  where e.status = 'aguardando_pagamento' and e.mp_payment_id is not null;
$$;

create or replace function public.ensaio_natal_pagamento(p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and status = 'aguardando_pagamento' for update;
  if not found then return; end if;
  if p_status = 'approved' then
    update ensaio_natal set pago_em = now(), updated_at = now(),
      status = case when v.tipo = 'pacote' then 'aguardando_tutor' else 'na_fila' end where id = p_id;
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
      case when v.tipo = 'pacote'
        then E'Pagamento confirmado! 🎉\n\nAgora me manda *1 foto sua* (de frente, bem iluminada, só você na foto) pra eu fazer a foto de vocês juntos 📸'
        else 'Pagamento confirmado! 🎉 Em alguns minutos te mando a foto d(o/a) *' || coalesce(v.pet_nome, 'seu pet') || '* 🎄' end));
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (v.empresa_id, 'whatsapp_atendimento', '💰 Ensaio de Natal vendido',
            'R$ ' || replace(to_char(v.valor, 'FM990.00'), '.', ',') || ' (' || v.tipo || ') — ' || coalesce(v.pet_nome, 'pet') || ' · …' || right(v.telefone, 4));
  elsif p_status in ('cancelled', 'rejected', 'expired') then
    update ensaio_natal set status = 'recusado', erro = 'pix ' || p_status, updated_at = now() where id = p_id;
  end if;
end $$;

do $$
declare f text;
begin
  foreach f in array array['ensaio_natal_envios()','ensaio_natal_fotos_baixar()','ensaio_natal_foto_salvar(uuid, text, text)',
    'ensaio_natal_proximo()','ensaio_natal_concluir(uuid, text, text, text)','ensaio_natal_concluir_pago(uuid, text[], text[], text)',
    'ensaio_natal_pix_a_criar()','ensaio_natal_pix_criado(uuid, text, text, text)','ensaio_natal_pagamentos_a_conferir()',
    'ensaio_natal_pagamento(uuid, text)','_ensaio_natal_paga_interceptar(uuid)','_ensaio_natal_interceptar(uuid)',
    '_ensaio_natal_interceptar_gratis(uuid)','_ensaio_natal_enviar(uuid, uuid, text, jsonb, integer)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
end $$;
