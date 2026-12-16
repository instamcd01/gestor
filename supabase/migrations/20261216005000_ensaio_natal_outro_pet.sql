-- Ensaio pago para OUTRO pet (pedido do Lucas 15/12): ao tocar em pacote/avulsa, pergunta "pra <pet> ou outro pet?".
-- Outro pet: depois do Pix pago, pede foto + nome do novo pet (e no pacote, depois, a foto do tutor).
alter table public.ensaio_natal drop constraint if exists ensaio_natal_status_check;
alter table public.ensaio_natal add constraint ensaio_natal_status_check check (status = any (array[
  'convidado','aguardando_foto','aguardando_nome','na_fila','gerando','enviado','erro','recusado',
  'aguardando_pix','aguardando_pagamento','aguardando_tutor','escolhendo_pet']));

create or replace function public._ensaio_natal_paga_proximo_passo(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
-- pet definido (foto + nome): pacote pede a foto do tutor, avulsa vai pra fila
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id;
  update ensaio_natal set status = case when v.tipo = 'pacote' then 'aguardando_tutor' else 'na_fila' end, updated_at = now() where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    case when v.tipo = 'pacote'
      then E'Agora me manda *1 foto sua* (de frente, bem iluminada, só você na foto) pra eu fazer a foto de vocês juntos 📸'
      else 'Perfeito! 🎄 Em alguns minutos te mando a foto de *' || coalesce(v.pet_nome, 'seu pet') || '*' end));
end $$;

create or replace function public._ensaio_natal_paga_interceptar(p_conversa uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_cv conversas%rowtype; v_m mensagens%rowtype; v_tel text; v_botao text; v_txt text; v_nome text;
        g ensaio_natal%rowtype; p ensaio_natal%rowtype; v_tipo text; v_valor numeric; v_img mensagens%rowtype;
begin
  select * into v_cv from conversas where id = p_conversa;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming' order by created_at desc limit 1;
  if not found then return null; end if;
  v_tel := regexp_replace(coalesce(v_cv.telefone, ''), '\D', '', 'g');
  v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id', v_m.metadata->'whatsapp'->'button'->>'payload');
  select * into g from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9) and tipo = 'gratis' limit 1;

  -- 1) escolheu pacote/avulsa
  if v_botao in ('ensaio_pacote', 'ensaio_avulsa') then
    v_tipo := case v_botao when 'ensaio_pacote' then 'pacote' else 'avulsa' end;
    v_valor := case v_tipo when 'pacote' then 19.90 else 9.90 end;
    select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and tipo <> 'gratis' and status in ('aguardando_pix', 'aguardando_pagamento') order by updated_at desc limit 1;
    if found then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Já te mandei o Pix logo acima 👆 Assim que cair, eu te aviso!'));
      return 'ensaio_natal';
    end if;
    delete from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9) and status = 'escolhendo_pet';
    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, valor)
    values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, v_tipo, 'escolhendo_pet', v_valor);
    if g.pet_nome is not null and g.foto_media_id is not null then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, jsonb_build_object('type', 'interactive', 'interactive',
        jsonb_build_object('type', 'button', 'body', jsonb_build_object('text', 'É pra *' || g.pet_nome || '* ou pra outro pet? 🐾'),
          'action', jsonb_build_object('buttons', jsonb_build_array(
            jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_pet_mesmo', 'title', left('Pra ' || g.pet_nome, 20))),
            jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_pet_outro', 'title', 'Outro pet')))))));
      return 'ensaio_natal';
    end if;
    v_botao := 'ensaio_pet_outro';   -- não tem pet da grátis: segue como outro pet
  end if;

  -- 2) escolheu o pet → gera o Pix
  if v_botao in ('ensaio_pet_mesmo', 'ensaio_pet_outro') then
    select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and status = 'escolhendo_pet' order by updated_at desc limit 1;
    if not found then return 'ensaio_natal'; end if;
    if v_botao = 'ensaio_pet_mesmo' then
      update ensaio_natal set status = 'aguardando_pix', pet_nome = g.pet_nome, foto_media_id = g.foto_media_id,
        foto_mensagem_id = g.foto_mensagem_id, foto_b64 = g.foto_b64, foto_b64_media = g.foto_b64_media, updated_at = now() where id = p.id;
    else
      update ensaio_natal set status = 'aguardando_pix', updated_at = now() where id = p.id;
    end if;
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
      'Oba! 🎉 Vou gerar o Pix de *R$ ' || replace(to_char(p.valor, 'FM990.00'), '.', ',') || '* pra você, só um instante…'));
    return 'ensaio_natal';
  end if;

  if v_botao = 'ensaio_nao_paga' then
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Tranquilo! Feliz Natal pra vocês 🎄🐾'));
    return 'ensaio_natal';
  end if;

  -- 3) paga de outro pet: foto e nome do novo pet (mesma lógica da grátis, aceita foto+nome em sequência)
  select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
     and tipo <> 'gratis' and status in ('aguardando_foto', 'aguardando_nome') order by updated_at desc limit 1;
  if found then
    if p.status = 'aguardando_foto' then
      select * into v_img from mensagens where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image'
         and created_at >= p.updated_at - interval '5 seconds' order by created_at desc limit 1;
      if found then
        v_nome := nullif(trim(v_img.metadata->'whatsapp'->'image'->>'caption'), '');
        if v_nome is not null and (length(v_nome) > 25 or v_nome ~ '\s\S+\s') then v_nome := null; end if;
        update ensaio_natal set foto_media_id = v_img.metadata->'whatsapp'->'image'->>'id', foto_mensagem_id = v_img.id,
          foto_em = now(), pet_nome = coalesce(p.pet_nome, initcap(v_nome)), status = 'aguardando_nome', updated_at = now() where id = p.id;
        select * into p from ensaio_natal where id = p.id;
      end if;
    end if;
    if p.pet_nome is null and v_m.tipo = 'text' then
      v_txt := trim(regexp_replace(regexp_replace(trim(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, '')),
                 '^(o nome (dele|dela) é|o nome é|nome:?|é|ele se chama|ela se chama|se chama|chama)\s+', '', 'i'), '[!.,🐾❤️😍🥰]+$', ''));
      if length(v_txt) between 2 and 20 and v_txt !~ '[?0-9]' and array_length(regexp_split_to_array(v_txt, '\s+'), 1) <= 3
         and lower(v_txt) !~ '^(obrigad|valeu|ok|oi|ol[aá]|bom dia|boa (tarde|noite)|sim|n[aã]o|t[aá]|blz|beleza|kk|haha|pode|certo|show|top|perfeito|legal|aguard|espera|j[aá])' then
        update ensaio_natal set pet_nome = initcap(v_txt), updated_at = now() where id = p.id;
        select * into p from ensaio_natal where id = p.id;
      end if;
    end if;
    if p.foto_media_id is not null and p.pet_nome is not null then
      perform _ensaio_natal_paga_proximo_passo(p.id);
      return 'ensaio_natal';
    elsif p.foto_media_id is not null then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Que foto linda! 😍 Qual é o *nome* dele(a)? (vai escrito na foto)'));
      return 'ensaio_natal';
    elsif p.pet_nome is not null and v_m.tipo = 'text' then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Que nome lindo! Agora me manda a *foto* de ' || p.pet_nome || ' 📸'));
      return 'ensaio_natal';
    end if;
    return null;
  end if;

  -- 4) pacote: foto do tutor
  select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
     and tipo = 'pacote' and status = 'aguardando_tutor' order by updated_at desc limit 1;
  if found then
    select * into v_img from mensagens where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image'
       and created_at >= p.updated_at - interval '5 seconds' order by created_at desc limit 1;
    if found then
      update ensaio_natal set tutor_media_id = v_img.metadata->'whatsapp'->'image'->>'id', status = 'na_fila', updated_at = now() where id = p.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        'Recebi! 📸 Em alguns minutos te mando as 3 fotos de *' || coalesce(p.pet_nome, 'seu pet') || '* 🎄'));
      return 'ensaio_natal';
    end if;
  end if;
  return null;
exception when others then
  raise warning 'ensaio_natal paga interceptar: %', sqlerrm;
  return null;
end $$;

-- pagamento aprovado: pet já definido → próximo passo; outro pet → pede foto + nome
create or replace function public.ensaio_natal_pagamento(p_id uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and status = 'aguardando_pagamento' for update;
  if not found then return; end if;
  if p_status = 'approved' then
    update ensaio_natal set pago_em = now(), updated_at = now() where id = p_id;
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (v.empresa_id, 'whatsapp_atendimento', '💰 Ensaio de Natal vendido',
            'R$ ' || replace(to_char(v.valor, 'FM990.00'), '.', ',') || ' (' || v.tipo || ') — ' || coalesce(v.pet_nome, 'outro pet') || ' · …' || right(v.telefone, 4));
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto('Pagamento confirmado! 🎉'));
    if v.foto_media_id is null then
      update ensaio_natal set status = 'aguardando_foto', updated_at = now() where id = p_id;
      perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
        E'Agora me manda *1 foto do pet* (de frente e bem iluminada) e me diz o *nome* dele 🐾'));
    else
      perform _ensaio_natal_paga_proximo_passo(p_id);
    end if;
  elsif p_status in ('cancelled', 'rejected', 'expired') then
    update ensaio_natal set status = 'recusado', erro = 'pix ' || p_status, updated_at = now() where id = p_id;
  end if;
end $$;

-- n8n baixa a foto do pet também quando o pacote já está esperando o tutor
create or replace function public.ensaio_natal_fotos_baixar()
returns table (id uuid, foto_media_id text) language sql security definer set search_path = public as $$
  (select e.id, e.foto_media_id from ensaio_natal e
    where e.foto_media_id is not null and e.foto_b64_media is distinct from e.foto_media_id
      and e.status in ('aguardando_nome', 'na_fila', 'aguardando_tutor') and e.updated_at > now() - interval '2 days')
  union all
  (select e.id, e.tutor_media_id from ensaio_natal e
    where e.tutor_media_id is not null and e.tutor_b64_media is distinct from e.tutor_media_id
      and e.status = 'na_fila' and e.updated_at > now() - interval '2 days')
  limit 5;
$$;

revoke all on function public._ensaio_natal_paga_proximo_passo(uuid) from public, anon, authenticated;
grant execute on function public._ensaio_natal_paga_proximo_passo(uuid) to service_role;
