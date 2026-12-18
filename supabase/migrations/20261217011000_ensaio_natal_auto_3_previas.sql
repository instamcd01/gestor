-- 17/12 (fluxo novo, ideia do Lucas): o lead do ensaio manda JUNTAS a foto do pet, a foto dele e o nome →
-- o robô gera 3 PRÉVIAS numeradas (1 você com o pet · 2 lareira · 3 gorro; sem foto da pessoa: lareira · gorro · trenó)
-- guardando as LIMPAS → manda as 3 + preços (1 = R$ 9,90 · as 3 = R$ 19,90) → cliente responde número/"todas"/botão →
-- Pix → entrega na hora as limpas escolhidas (sem gerar de novo).
-- Reaproveita o "Ensaio manual" (tipo 'manual': robô gera resultados.fotos, Pix pago → _ensaio_natal_manual_entregar).
-- Linha automática = tipo 'manual' com resultados.auto = true e resultados.ordem (o número que o cliente vê = posição).
-- Desligar: insert into ensaio_natal_vigia (chave, em) values ('auto3_desligado', now());

-- 1) Convite: pede as duas fotos e o nome de uma vez
create or replace function public._ensaio_natal_convite_previa(p_empresa uuid, p_conversa uuid, p_tel text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_link text := _ensaio_natal_exemplo_link();
begin
  perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, _ensaio_natal_texto(
    E'🎄 *Ensaio de Natal*: um retrato de estúdio de *você com o seu pet*, como no exemplo abaixo.\n\n' ||
    E'Quer ver como fica *antes de pagar*? Me manda aqui:\n' ||
    E'📸 *1 foto do seu pet* (de frente e bem iluminada)\n' ||
    E'🤳 *1 foto sua* (do peito pra cima)\n' ||
    E'✍️ o *nome* dele\n\n' ||
    E'Em poucos minutos te mando *3 prévias grátis* 🐾'));
  if v_link is not null then
    perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v_link, 'caption', 'Os cenários do Ensaio de Natal 🎄')), 4);
  end if;
end $function$;

-- 2) Foto da pessoa na conversa: a OUTRA imagem (não a do pet), desde um momento.
-- A transcrição (tipo=pet/outro) vem do atendente IA e só existe em ~metade das imagens → não dá pra exigir:
-- prefere a que foi classificada como não-pet; sem classificação, aceita, e a linha fica "incerta"
-- (o robô manda as duas fotos pro Flow e o modelo descobre qual é o pet).
create or replace function public._ensaio_natal_foto_pessoa(p_conversa uuid, p_desde timestamptz, p_exceto uuid)
 returns mensagens language sql stable security definer set search_path to 'public'
as $function$
  select * from mensagens
   where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image' and created_at >= p_desde
     and id is distinct from p_exceto
     and coalesce(transcricao, '') !~ '^\s*\[?(foto\]\s*)?tipo=pet'
   order by coalesce(transcricao, '') ~ '^\s*\[?(foto\]\s*)?tipo=' desc, created_at desc limit 1
$function$;

-- foto confirmada como de pet / de pessoa pela transcrição
create or replace function public._ensaio_natal_foto_certa(p_msg uuid, p_pet boolean)
 returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select coalesce((select case when p_pet then transcricao ~ '^\s*\[?(foto\]\s*)?tipo=pet'
                               else transcricao ~ '^\s*\[?(foto\]\s*)?tipo=' and transcricao !~ '^\s*\[?(foto\]\s*)?tipo=pet' end
                     from mensagens where id = p_msg), false)
$function$;

-- 3) Prévia com foto + nome prontos vira a linha automática (antes de ir pra fila)
create or replace function public._ensaio_natal_auto_trg()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare p mensagens%rowtype; v_ordem text[]; v_incerto boolean := false;
begin
  if new.tipo <> 'previa' or new.status <> 'na_fila' or old.status = 'na_fila' or coalesce(new.cena, 'cenario') <> 'cenario'
     or exists (select 1 from ensaio_natal_vigia where chave = 'auto3_desligado') then
    return new;
  end if;
  select * into p from _ensaio_natal_foto_pessoa(new.conversa_id, coalesce(new.convidado_em, now() - interval '1 day') - interval '5 minutes', new.foto_mensagem_id);
  if p.id is not null then
    new.tutor_media_id := p.metadata->'whatsapp'->'image'->>'id';
    v_ordem := array['tutor', 'cenario', 'gorro'];
    v_incerto := not (_ensaio_natal_foto_certa(new.foto_mensagem_id, true) and _ensaio_natal_foto_certa(p.id, false));
  else
    v_ordem := array['cenario', 'gorro', 'treno'];
    -- não trava: gera as 3 do pet e convida a mandar a foto dela (vira mais uma prévia)
    perform _ensaio_natal_enviar(new.empresa_id, new.conversa_id, new.telefone, _ensaio_natal_texto(
      E'Ah, e se quiser sair *junto com ' || coalesce(new.pet_nome, 'ele') || E'* na foto, me manda *1 foto sua* 🥰 que eu faço mais uma com vocês!'), 6);
  end if;
  new.tipo := 'manual';
  new.cena := null;
  new.tentativas := 0;
  new.resultados := jsonb_build_object('auto', true, 'ordem', to_jsonb(v_ordem), 'pendentes', to_jsonb(v_ordem), 'fotos', '{}'::jsonb,
                                       'incerto', v_incerto);
  return new;
end $function$;

drop trigger if exists ensaio_natal_auto on public.ensaio_natal;
create trigger ensaio_natal_auto before update of status on public.ensaio_natal
  for each row execute function public._ensaio_natal_auto_trg();

-- 4) Robô só pega a linha manual com foto da pessoa depois que ela foi baixada
do $do$
declare f text;
begin
  f := pg_get_functiondef('public.ensaio_natal_proximo'::regproc);
  if position('tipo <> ''manual'' or tutor_media_id is null' in f) = 0 then
    f := replace(f, $a$and (p_manual or tipo <> 'manual')$a$,
      $a$and (p_manual or tipo <> 'manual') and (tipo <> 'manual' or tutor_media_id is null or tutor_b64_media = tutor_media_id)$a$);
    execute f;
  end if;
  -- e entrega ao robô a marca "incerto" (fotos do pet e da pessoa sem confirmação)
  f := pg_get_functiondef('public.ensaio_natal_proximo'::regproc);
  if position('''incerto''' in f) = 0 then
    f := replace(f, $a$'sem_moldura', case when v.tipo = 'manual'$a$,
      $a$'incerto', case when v.tipo = 'manual' then coalesce((v.resultados->>'incerto')::boolean, false) end,
    'sem_moldura', case when v.tipo = 'manual'$a$);
    if position('''incerto''' in f) = 0 then raise exception 'patch incerto do proximo não encaixou'; end if;
    execute f;
  end if;
end $do$;

-- 5) Mensagem dos preços (botões + resposta escrita)
create or replace function public._ensaio_natal_auto_precos(v ensaio_natal, p_atraso int)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare n int := jsonb_array_length(coalesce(v.resultados->'previas_enviadas', '[]'));
begin
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'interactive',
    'interactive', jsonb_build_object('type', 'button',
      'body', jsonb_build_object('text',
        'Essas são as prévias de *' || coalesce(v.pet_nome, 'seu pet') || E'* 😍🎄 (com marca d''água; a de verdade sai *em alta e sem marca*)\n\n' ||
        case when n >= 3 then E'⭐ *As ' || n || ' por R$ ' || case when n <= 3 then '19,90' else '34,90' end || E'*\n• 1 foto por R$ 9,90\n\n'
             else E'• 1 foto por R$ 9,90\n• as ' || n || E' por R$ 19,90\n\n' end ||
        E'Me responde *todas* ou o *número* da foto que você quer 👇'),
      'action', jsonb_build_object('buttons', jsonb_build_array(
        jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'auto_todas', 'title', 'Quero todas')),
        jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'auto_uma', 'title', 'Só 1 (R$ 9,90)')))))), p_atraso);
end $function$;

-- 6) Robô terminou: na linha automática manda as prévias novas (numeradas pela ordem) + preços
create or replace function public.ensaio_natal_manual_concluir(p_id uuid, p_erro text default null)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; e text; i int; v_n int := 0; v_env jsonb; v_primeira boolean;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' for update;
  if not found then return; end if;
  if p_erro is not null and v.tentativas < 3 then
    update ensaio_natal set status = 'na_fila', erro = left(p_erro, 500), updated_at = now() where id = p_id;
    return;
  end if;
  update ensaio_natal set status = 'revisar', erro = left(p_erro, 500), gerado_em = now(), updated_at = now(),
         resultados = jsonb_set(resultados, '{pendentes}', '[]') where id = p_id
  returning * into v;
  if coalesce(v.resultados->>'auto', '') <> 'true' then
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (v.empresa_id, 'whatsapp_atendimento', '🎄 Ensaio manual pronto',
            'As fotos de ' || coalesce(v.pet_nome, 'pet') || ' (…' || right(v.telefone, 4) || ') estão prontas pra escolher. Redes Sociais → Ensaio manual.');
    return;
  end if;
  -- automático
  v_env := coalesce(v.resultados->'previas_enviadas', '[]');
  v_primeira := jsonb_array_length(v_env) = 0;
  for i in 1 .. jsonb_array_length(v.resultados->'ordem') loop
    e := v.resultados->'ordem'->>(i - 1);
    if v.resultados->'fotos'->e->>'previa_link' is null or v_env ? e then continue; end if;
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v.resultados->'fotos'->e->>'previa_link',
        'caption', '*' || i || '* · ' || case e when 'tutor' then 'Você com ' || coalesce(v.pet_nome, 'seu pet') else _ensaio_natal_manual_cena(e)->>'nome' end)), v_n * 2);
    v_env := v_env || to_jsonb(e);
    v_n := v_n + 1;
  end loop;
  if v_n = 0 then
    perform registrar_alerta_sistema('Ensaio automático: robô não gerou nenhuma prévia',
      coalesce(v.pet_nome, 'pet') || ' (…' || right(v.telefone, 4) || '): ' || coalesce(left(p_erro, 200), 'sem erro'));
    return;
  end if;
  update ensaio_natal set resultados = jsonb_set(resultados, '{previas_enviadas}', v_env) where id = p_id returning * into v;
  if v.status = 'revisar' then
    perform _ensaio_natal_auto_precos(v, v_n * 2 + 3);
  end if;
end $function$;

-- 7) Respostas do cliente na linha automática (número, "todas", botão, foto dele); o resto segue como no manual
create or replace function public._ensaio_natal_manual_guarda(p_conversa uuid)
 returns text language plpgsql security definer set search_path to 'public'
as $function$
declare v_m mensagens%rowtype; v_txt text; v_bot text; r ensaio_natal%rowtype; v_env text[]; v_esc text[]; v_lista text; v_valor numeric; n int;
begin
  select * into r from ensaio_natal where conversa_id = p_conversa and tipo = 'manual'
     and status not in ('enviado', 'recusado', 'erro') and updated_at > now() - interval '2 days'
   order by updated_at desc limit 1;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming' order by created_at desc limit 1;
  v_txt := lower(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, ''));
  v_bot := coalesce(v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id', v_m.metadata->'whatsapp'->'interactive'->'list_reply'->>'id');
  if v_bot is null and v_txt ~ 'ra[cç][aã]o|petisco|areia|entrega|pedido|produto|tem .* (pra|para) (c[aã]o|gato|cachorro)' then return 'loja'; end if;

  if coalesce(r.resultados->>'auto', '') = 'true' then
    -- foto da pessoa chegando depois: vira mais uma prévia "você com o pet"
    if v_m.tipo = 'image' and r.tutor_media_id is null and not (r.resultados->'ordem' ? 'tutor')
       and coalesce(v_m.transcricao, '') !~ '^\s*\[?(foto\]\s*)?tipo=pet' and r.status in ('na_fila', 'gerando', 'revisar') then
      update ensaio_natal set tutor_media_id = v_m.metadata->'whatsapp'->'image'->>'id', updated_at = now(),
             status = case when status = 'revisar' then 'na_fila' else status end, tentativas = 0,
             resultados = jsonb_set(jsonb_set(jsonb_set(resultados, '{ordem}', (resultados->'ordem') || '"tutor"'),
                                    '{pendentes}', coalesce(resultados->'pendentes', '[]') || '"tutor"'),
                                    '{incerto}', to_jsonb(not (_ensaio_natal_foto_certa(foto_mensagem_id, true) and _ensaio_natal_foto_certa(v_m.id, false))))
       where id = r.id;
      perform _ensaio_natal_enviar(r.empresa_id, r.conversa_id, r.telefone, _ensaio_natal_texto(
        'Recebi sua foto! 🥰 Em alguns minutos te mando a de vocês juntos'));
      return 'ensaio_manual';
    end if;
    if r.status = 'revisar' and r.resultados ? 'previas_enviadas' then
      v_env := array(select x from jsonb_array_elements_text(r.resultados->'ordem') x
                      where (r.resultados->'previas_enviadas') ? x);
      n := coalesce(array_length(v_env, 1), 0);
      if v_bot = 'auto_uma' then
        perform _ensaio_natal_enviar(r.empresa_id, r.conversa_id, r.telefone, _ensaio_natal_texto(
          'Qual delas? Me manda o *número* da foto 😊'));
        return 'ensaio_manual';
      end if;
      if v_bot = 'auto_todas' or v_txt ~ '(^|\W)(todas|todos|tudo|as tr[eê]s|os tr[eê]s|as 3|os 3|pacote)(\W|$)' then
        v_esc := array(select x from jsonb_array_elements_text(r.resultados->'ordem') x where (r.resultados->'previas_enviadas') ? x);
      elsif v_m.tipo = 'text' and length(v_txt) <= 40 then
        v_esc := array(select distinct v_env[d::int] from regexp_matches(v_txt, '(?:^|\D)([1-9])(?!\d)', 'g') m(a), unnest(m.a) d
                        where d::int <= n);
        if coalesce(array_length(v_esc, 1), 0) = 0 then v_esc := null; end if;
      end if;
      if v_esc is not null then
        -- 2 custam o mesmo que 3: leva todas
        if array_length(v_esc, 1) = 2 and n = 3 then v_esc := v_env; end if;
        v_esc := array(select x from unnest(v_env) with ordinality t(x, o) where x = any(v_esc) order by o);
        v_valor := _ensaio_natal_manual_valor(array_length(v_esc, 1));
        select string_agg('*' || array_position(v_env, x) || '* ' ||
                 case x when 'tutor' then 'Você com ' || coalesce(r.pet_nome, 'seu pet') else _ensaio_natal_manual_cena(x)->>'nome' end, E'\n')
          into v_lista from unnest(v_esc) x;
        update ensaio_natal set status = 'aguardando_pix', valor = v_valor, mp_payment_id = null, pix_qr = null, erro = null, updated_at = now(),
               resultados = jsonb_set(resultados, '{escolhidas}', to_jsonb(v_esc))
         where id = r.id;
        perform _ensaio_natal_enviar(r.empresa_id, r.conversa_id, r.telefone, _ensaio_natal_texto(
          E'Fechado! 🎄 ' || case when array_length(v_esc, 1) = 1 then 'Sua foto' else 'Suas ' || array_length(v_esc, 1) || ' fotos' end ||
          ' por *R$ ' || replace(to_char(v_valor, 'FM990.00'), '.', ',') || E'*:\n' || v_lista ||
          E'\n\nJá te mando o Pix 👇 Assim que cair, elas chegam aqui em alta e sem marca.'));
        return 'ensaio_manual';
      end if;
      if v_txt ~ 'quanto|valor|pre[cç]o|custa|\?' or v_m.tipo = 'interactive' then
        perform _ensaio_natal_auto_precos(r, 0);
        return 'ensaio_manual';
      end if;
    end if;
  end if;

  if r.status in ('revisar', 'aguardando_pix', 'aguardando_pagamento') and r.resultados ? 'previas_enviadas' then
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (r.empresa_id, 'whatsapp_atendimento', '🎄 Cliente respondeu no ensaio',
            coalesce(r.pet_nome, 'pet') || ' (…' || right(r.telefone, 4) || '): "' || left(coalesce(v_m.conteudo, '[' || v_m.tipo || ']'), 120) || '"');
  end if;
  return 'ensaio_manual';
exception when others then
  raise warning 'ensaio_natal manual guarda: %', sqlerrm;
  return null;
end $function$;
