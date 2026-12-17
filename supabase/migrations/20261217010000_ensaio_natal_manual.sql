-- Ensaio de Natal: modo MANUAL (Lucas, 17/12).
-- No Gestor (Redes Sociais → Ensaio manual) o Lucas anexa a foto do pet (e, se quiser, a da pessoa), põe o nome do pet
-- e o telefone. O robô do PC gera os 6 cenários de uma vez, cada um em 2 versões: LIMPA (alta, moldura paga) e
-- PRÉVIA (640 px com marca). Na tela ele escolhe quais prévias mandar pro cliente; o cliente diz quais quer;
-- ele marca as escolhidas e o sistema manda o Pix com o preço do pacote (1 = R$ 9,90 · até 3 = R$ 19,90 · até 6 = R$ 34,90).
-- Pagou → as escolhidas saem em alta sem marca. Também dá pra entregar direto (pago por fora).
-- Enquanto o ensaio manual está aberto, o robô automático do ensaio e a IA ficam calados nessa conversa
-- (quem conduz é o Lucas), menos em assunto de loja (ração, pedido, entrega).
--
-- resultados (tipo manual): {"pendentes": [...estilos a gerar], "fotos": {"<estilo>": {limpa_path, limpa_link, previa_path,
--   previa_link, em} | {erro}}, "previas_enviadas": [...], "escolhidas": [...]}

alter table ensaio_natal drop constraint ensaio_natal_tipo_check;
alter table ensaio_natal add constraint ensaio_natal_tipo_check
  check (tipo = any (array['gratis', 'previa', 'avulsa', 'pacote', 'completo', 'manual']));

-- número e nome de cada cenário (mesma ordem da lista da oferta automática)
create or replace function public._ensaio_natal_manual_cena(p_estilo text)
returns jsonb language sql immutable as $$
  select case p_estilo
    when 'tutor'   then '{"n": 1, "nome": "Com a família", "pessoa": true}'
    when 'cenario' then '{"n": 2, "nome": "Na lareira", "pessoa": false}'
    when 'noel'    then '{"n": 3, "nome": "Papai Noel", "pessoa": false}'
    when 'pijama'  then '{"n": 4, "nome": "Pijama em família", "pessoa": true}'
    when 'treno'   then '{"n": 5, "nome": "Trenó na neve", "pessoa": false}'
    when 'gorro'   then '{"n": 6, "nome": "Foto de perfil (gorro)", "pessoa": false}'
  end::jsonb
$$;

create or replace function public._ensaio_natal_manual_valor(p_qtd int)
returns numeric language sql immutable as $$
  select case when p_qtd <= 0 then null when p_qtd = 1 then 9.90 when p_qtd <= 3 then 19.90 else 34.90 end
$$;

-- ---------- Gestor (usuário logado da loja) ----------

create or replace function public.ensaio_natal_manual_criar(p_telefone text, p_pet_nome text, p_foto_b64 text,
  p_tutor_b64 text default null, p_pedido_especial text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_emp uuid := get_empresa_id(); v_tel text; v_cv conversas%rowtype; v_cli uuid; v_id uuid; v_est text[];
begin
  if v_emp is null then raise exception 'sem loja'; end if;
  v_tel := regexp_replace(coalesce(p_telefone, ''), '\D', '', 'g');
  if length(v_tel) in (10, 11) then v_tel := '55' || v_tel; end if;
  if length(v_tel) < 12 then raise exception 'Telefone inválido (use DDD + número)'; end if;
  if coalesce(trim(p_pet_nome), '') = '' then raise exception 'Falta o nome do pet'; end if;
  if coalesce(length(p_foto_b64), 0) < 1000 then raise exception 'Falta a foto do pet'; end if;
  select * into v_cv from conversas where empresa_id = v_emp and right(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), 9) = right(v_tel, 9)
   order by updated_at desc nulls last limit 1;
  if found then v_tel := regexp_replace(v_cv.telefone, '\D', '', 'g'); end if;  -- mesmo formato da conversa (envio)
  v_cli := coalesce(v_cv.cliente_id, (select id from clientes where empresa_id = v_emp
            and right(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), 9) = right(v_tel, 9) limit 1));
  v_est := case when coalesce(length(p_tutor_b64), 0) >= 1000
             then array['tutor', 'cenario', 'noel', 'pijama', 'treno', 'gorro']
             else array['cenario', 'noel', 'treno', 'gorro'] end;
  insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, pet_nome, pedido_especial,
                            foto_media_id, foto_b64_media, foto_b64, tutor_media_id, tutor_b64_media, tutor_b64, foto_em, resultados)
  values (v_emp, v_cli, v_cv.id, v_tel, 'manual', 'na_fila', trim(p_pet_nome), nullif(trim(coalesce(p_pedido_especial, '')), ''),
          'manual', 'manual', p_foto_b64,
          case when length(p_tutor_b64) >= 1000 then 'manual' end, case when length(p_tutor_b64) >= 1000 then 'manual' end,
          case when length(p_tutor_b64) >= 1000 then p_tutor_b64 end,
          now(), jsonb_build_object('pendentes', to_jsonb(v_est), 'fotos', '{}'::jsonb))
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'tem_conversa', v_cv.id is not null, 'estilos', to_jsonb(v_est));
end $$;

-- gerar de novo alguns cenários (não gostou / deu erro)
create or replace function public.ensaio_natal_manual_refazer(p_id uuid, p_estilos text[])
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; v_est text[];
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() for update;
  if not found then raise exception 'ensaio não encontrado'; end if;
  if v.status in ('enviado', 'aguardando_pix', 'aguardando_pagamento') then raise exception 'ensaio já cobrado/entregue'; end if;
  select array_agg(e) into v_est from unnest(p_estilos) e
   where _ensaio_natal_manual_cena(e) is not null and (not (_ensaio_natal_manual_cena(e)->>'pessoa')::boolean or v.tutor_b64 is not null);
  if v_est is null then raise exception 'nenhum cenário válido'; end if;
  update ensaio_natal set status = 'na_fila', tentativas = 0, erro = null, updated_at = now(),
         resultados = jsonb_set(jsonb_set(coalesce(resultados, '{}'), '{pendentes}', to_jsonb(v_est)), '{fotos}',
                      coalesce(resultados->'fotos', '{}') - v_est)
   where id = p_id;
  return jsonb_build_object('ok', true, 'estilos', to_jsonb(v_est));
end $$;

-- manda as prévias escolhidas (com o número de cada cenário) e, se pedir, o texto com os preços
create or replace function public.ensaio_natal_manual_enviar_previas(p_id uuid, p_estilos text[], p_com_texto boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; e text; c jsonb; f jsonb; v_n int := 0;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() for update;
  if not found then raise exception 'ensaio não encontrado'; end if;
  if v.conversa_id is null then raise exception 'Esse número não tem conversa no WhatsApp da loja: baixe as fotos e mande pelo seu WhatsApp'; end if;
  if not exists (select 1 from mensagens where conversa_id = v.conversa_id and direcao = 'incoming' and created_at > now() - interval '23 hours') then
    raise exception 'O cliente não escreve há mais de 23 h (o WhatsApp bloqueia): peça pra ele mandar uma mensagem e tente de novo';
  end if;
  for e in select x from unnest(p_estilos) x order by (_ensaio_natal_manual_cena(x)->>'n')::int loop
    c := _ensaio_natal_manual_cena(e); f := v.resultados->'fotos'->e;
    if c is null or f->>'previa_link' is null then continue; end if;
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', f->>'previa_link', 'caption', '*' || (c->>'n') || '* · ' || (c->>'nome'))), v_n * 2);
    v_n := v_n + 1;
  end loop;
  if v_n = 0 then raise exception 'nenhuma prévia pronta entre as escolhidas'; end if;
  if p_com_texto then
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
      'Olha ' || case when v_n = 1 then 'a prévia' else 'as prévias' end || ' de *' || coalesce(v.pet_nome, 'seu pet') || E'* 😍🎄\n\n' ||
      E'Me diz os *números* das que você quer:\n• 1 foto — R$ 9,90\n• 3 fotos — R$ 19,90\n• 6 fotos — R$ 34,90\n\n' ||
      E'A foto de verdade sai *em alta e sem a marca*.'), v_n * 2 + 3);
  end if;
  update ensaio_natal set updated_at = now(),
         resultados = jsonb_set(resultados, '{previas_enviadas}', to_jsonb(array(
           select distinct x from unnest(coalesce(array(select jsonb_array_elements_text(resultados->'previas_enviadas')), '{}') || p_estilos) x)))
   where id = p_id;
  return jsonb_build_object('ok', true, 'enviadas', v_n);
end $$;

-- cliente escolheu: grava as escolhidas, avisa quais são e manda o Pix (o robô do PC cria no Mercado Pago)
create or replace function public.ensaio_natal_manual_cobrar(p_id uuid, p_estilos text[])
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; v_est text[]; v_valor numeric; v_lista text;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() for update;
  if not found then raise exception 'ensaio não encontrado'; end if;
  if v.status = 'enviado' then raise exception 'esse ensaio já foi entregue'; end if;
  if v.status = 'aguardando_pagamento' then raise exception 'o Pix já foi mandado: espere pagar ou entregue direto'; end if;
  if v.conversa_id is null then raise exception 'Esse número não tem conversa no WhatsApp da loja: receba por fora e use "Entregar"'; end if;
  if not exists (select 1 from empresa_mercadopago where empresa_id = v.empresa_id) then raise exception 'Mercado Pago não configurado'; end if;
  if not exists (select 1 from mensagens where conversa_id = v.conversa_id and direcao = 'incoming' and created_at > now() - interval '23 hours') then
    raise exception 'O cliente não escreve há mais de 23 h (o WhatsApp bloqueia): peça pra ele mandar uma mensagem e tente de novo';
  end if;
  select array_agg(x order by (_ensaio_natal_manual_cena(x)->>'n')::int) into v_est
    from (select distinct x from unnest(p_estilos) x) t where v.resultados->'fotos'->x->>'limpa_link' is not null;
  if v_est is null then raise exception 'escolha pelo menos 1 foto pronta'; end if;
  v_valor := _ensaio_natal_manual_valor(array_length(v_est, 1));
  select string_agg('*' || (_ensaio_natal_manual_cena(x)->>'n') || '* ' || (_ensaio_natal_manual_cena(x)->>'nome'), E'\n') into v_lista from unnest(v_est) x;
  update ensaio_natal set status = 'aguardando_pix', valor = v_valor, mp_payment_id = null, pix_qr = null, erro = null, updated_at = now(),
         resultados = jsonb_set(resultados, '{escolhidas}', to_jsonb(v_est))
   where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    E'Fechado! 🎄 ' || case when array_length(v_est, 1) = 1 then 'Sua foto' else 'Suas fotos' end || E':\n' || v_lista ||
    E'\n\nJá te mando o Pix 👇'));
  return jsonb_build_object('ok', true, 'valor', v_valor, 'qtd', array_length(v_est, 1));
end $$;

-- entrega interna: manda as limpas escolhidas (usada pelo pagamento e pelo "Entregar" do Gestor)
create or replace function public._ensaio_natal_manual_entregar(p_id uuid)
returns int language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; v_links text[]; v_paths text[];
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' for update;
  select array_agg(v.resultados->'fotos'->x->>'limpa_link' order by o), array_agg(v.resultados->'fotos'->x->>'limpa_path' order by o)
    into v_links, v_paths
    from jsonb_array_elements_text(v.resultados->'escolhidas') with ordinality t(x, o)
   where v.resultados->'fotos'->x->>'limpa_link' is not null;
  if v_links is null then raise exception 'nenhuma foto escolhida pronta'; end if;
  update ensaio_natal set status = 'enviado', enviado_em = now(), resultado_path = v_paths[1], updated_at = now() where id = p_id;
  if v.conversa_id is not null then perform _ensaio_natal_entregar_pago(v, v_links); end if;
  return array_length(v_links, 1);
end $$;

-- "Entregar" no Gestor: pago por fora (ou já confirmado). Grava as escolhidas e o valor do pacote.
create or replace function public.ensaio_natal_manual_entregar(p_id uuid, p_estilos text[] default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; v_est text[]; v_n int;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() for update;
  if not found then raise exception 'ensaio não encontrado'; end if;
  if v.status = 'enviado' then raise exception 'esse ensaio já foi entregue'; end if;
  if p_estilos is not null then
    select array_agg(x order by (_ensaio_natal_manual_cena(x)->>'n')::int) into v_est
      from (select distinct x from unnest(p_estilos) x) t where v.resultados->'fotos'->x->>'limpa_link' is not null;
    if v_est is null then raise exception 'escolha pelo menos 1 foto pronta'; end if;
    update ensaio_natal set resultados = jsonb_set(resultados, '{escolhidas}', to_jsonb(v_est)),
           valor = _ensaio_natal_manual_valor(array_length(v_est, 1)) where id = p_id;
  end if;
  update ensaio_natal set pago_em = coalesce(pago_em, now()) where id = p_id;
  v_n := _ensaio_natal_manual_entregar(p_id);
  return jsonb_build_object('ok', true, 'fotos', v_n, 'whatsapp', v.conversa_id is not null);
end $$;

create or replace function public.ensaio_natal_manual_cancelar(p_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  update ensaio_natal set status = 'recusado', erro = 'cancelado no Gestor', updated_at = now()
   where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() and status <> 'enviado';
  return jsonb_build_object('ok', found);
end $$;

-- ---------- Robô do PC (chave secreta) ----------

create or replace function public.ensaio_natal_manual_foto(p_id uuid, p_estilo text, p_dados jsonb)
returns void language sql security definer set search_path to 'public' as $$
  update ensaio_natal set updated_at = now(),
         resultados = jsonb_set(coalesce(resultados, '{}'), array['fotos', p_estilo], p_dados || jsonb_build_object('em', now()))
   where id = p_id and tipo = 'manual';
$$;

create or replace function public.ensaio_natal_manual_concluir(p_id uuid, p_erro text default null)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' for update;
  if not found then return; end if;
  if p_erro is not null and v.tentativas < 3 then
    update ensaio_natal set status = 'na_fila', erro = left(p_erro, 500), updated_at = now() where id = p_id;
    return;
  end if;
  update ensaio_natal set status = 'revisar', erro = left(p_erro, 500), gerado_em = now(), updated_at = now(),
         resultados = jsonb_set(resultados, '{pendentes}', '[]') where id = p_id;
  insert into notificacoes (empresa_id, tipo, titulo, mensagem)
  values (v.empresa_id, 'whatsapp_atendimento', '🎄 Ensaio manual pronto',
          'As fotos de ' || coalesce(v.pet_nome, 'pet') || ' (…' || right(v.telefone, 4) || ') estão prontas pra escolher. Redes Sociais → Ensaio manual.');
end $$;

revoke all on function public.ensaio_natal_manual_foto(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.ensaio_natal_manual_concluir(uuid, text) from public, anon, authenticated;
revoke all on function public._ensaio_natal_manual_entregar(uuid) from public, anon, authenticated;
revoke all on function public.ensaio_natal_manual_criar(text, text, text, text, text) from public, anon;
revoke all on function public.ensaio_natal_manual_refazer(uuid, text[]) from public, anon;
revoke all on function public.ensaio_natal_manual_enviar_previas(uuid, text[], boolean) from public, anon;
revoke all on function public.ensaio_natal_manual_cobrar(uuid, text[]) from public, anon;
revoke all on function public.ensaio_natal_manual_entregar(uuid, text[]) from public, anon;
revoke all on function public.ensaio_natal_manual_cancelar(uuid) from public, anon;
grant execute on function public.ensaio_natal_manual_criar(text, text, text, text, text) to authenticated;
grant execute on function public.ensaio_natal_manual_refazer(uuid, text[]) to authenticated;
grant execute on function public.ensaio_natal_manual_enviar_previas(uuid, text[], boolean) to authenticated;
grant execute on function public.ensaio_natal_manual_cobrar(uuid, text[]) to authenticated;
grant execute on function public.ensaio_natal_manual_entregar(uuid, text[]) to authenticated;
grant execute on function public.ensaio_natal_manual_cancelar(uuid) to authenticated;

-- ---------- Fila: o robô recebe os cenários pendentes; manual (6 fotos no Flow) pode levar até 45 min ----------
-- p_manual: só o robô novo (que sabe gerar o manual) pega o manual; o antigo, se ainda estiver rodando, não.
drop function public.ensaio_natal_proximo(boolean);
create or replace function public.ensaio_natal_proximo(p_previa boolean default false, p_manual boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v ensaio_natal%rowtype; o ensaio_natal%rowtype; v_reuso jsonb; v_pe text;
begin
  insert into ensaio_natal_vigia (chave, em) values ('robo_visto', now())
    on conflict (chave) do update set em = excluded.em;
  if p_previa then
    insert into ensaio_natal_vigia (chave, em) values ('robo_previa', now())
      on conflict (chave) do update set em = excluded.em;
  end if;
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and tentativas < 3
     and updated_at < now() - case when tipo in ('completo', 'manual') then interval '45 minutes' else interval '15 minutes' end;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and (not _ensaio_natal_precisa_tutor(tipo, cena) or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
     and (p_previa or tipo <> 'previa') and (p_manual or tipo <> 'manual')
   order by (tipo in ('gratis', 'previa')), updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  if v.origem_id is not null then
    select * into o from ensaio_natal where id = v.origem_id and tipo = 'previa' and resultados ? 'limpa_path';
    if found and (v.tipo in ('pacote', 'completo') or coalesce(v.cena, 'cenario') = coalesce(o.cena, 'cenario')) then
      v_reuso := jsonb_build_object(coalesce(o.cena, 'cenario'), jsonb_build_object('path', o.resultados->>'limpa_path', 'link', o.resultados->>'limpa_link'));
    end if;
  end if;
  v_pe := coalesce(v.pedido_especial, case when v.tipo <> 'manual' then (select e2.pedido_especial from ensaio_natal e2
            where e2.empresa_id = v.empresa_id and right(e2.telefone, 9) = right(v.telefone, 9)
              and e2.pedido_especial is not null and e2.updated_at > now() - interval '3 days'
            order by e2.updated_at desc limit 1) end);
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64, 'reuso', v_reuso,
    'pendentes', case when v.tipo = 'manual' then v.resultados->'pendentes' end,
    'feitas', case when v.tipo = 'manual' then (select coalesce(jsonb_agg(k), '[]') from jsonb_object_keys(coalesce(v.resultados->'fotos', '{}')) k
                                                where v.resultados->'fotos'->k ? 'limpa_link') end,
    'pedido_especial', case when v.tipo in ('avulsa', 'pacote', 'completo', 'manual') or (v.tipo = 'previa' and v.cena = 'tutor') then v_pe end);
end $function$;

-- ---------- Pagamento: manual pago → entrega as escolhidas ----------
create or replace function public.ensaio_natal_pagamento(p_id uuid, p_status text)
returns void language plpgsql security definer set search_path to 'public' as $function$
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
    if v.tipo = 'manual' then
      perform _ensaio_natal_manual_entregar(p_id);
    elsif v.foto_media_id is null then
      update ensaio_natal set status = 'aguardando_foto', updated_at = now() where id = p_id;
      perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
        E'Agora me manda *1 foto do pet* (de frente e bem iluminada) e me diz o *nome* dele 🐾'));
    else
      perform _ensaio_natal_paga_proximo_passo(p_id);
    end if;
  elsif p_status in ('cancelled', 'rejected', 'expired') then
    update ensaio_natal set status = case when v.tipo = 'manual' then 'revisar' else 'recusado' end,
           erro = 'pix ' || p_status, updated_at = now() where id = p_id;
  end if;
end $function$;

-- ---------- Conversa: com ensaio manual aberto, o robô do ensaio e a IA não respondem (o Lucas conduz) ----------
create or replace function public._ensaio_natal_manual_guarda(p_conversa uuid)
returns text language plpgsql security definer set search_path to 'public' as $$
declare v_m mensagens%rowtype; v_txt text; r ensaio_natal%rowtype;
begin
  select * into r from ensaio_natal where conversa_id = p_conversa and tipo = 'manual'
     and status not in ('enviado', 'recusado', 'erro') and updated_at > now() - interval '2 days'
   order by updated_at desc limit 1;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming' order by created_at desc limit 1;
  v_txt := lower(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, ''));
  -- assunto de loja (ração, entrega, pedido...) segue pro atendimento normal
  if v_txt ~ 'ra[cç][aã]o|petisco|areia|entrega|pedido|produto|tem .* (pra|para) (c[aã]o|gato|cachorro)' then return 'loja'; end if;
  if r.status in ('revisar', 'aguardando_pix', 'aguardando_pagamento') and r.resultados ? 'previas_enviadas' then
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (r.empresa_id, 'whatsapp_atendimento', '🎄 Cliente respondeu no ensaio',
            coalesce(r.pet_nome, 'pet') || ' (…' || right(r.telefone, 4) || '): "' || left(coalesce(v_m.conteudo, '[' || v_m.tipo || ']'), 120) || '"');
  end if;
  return 'ensaio_manual';
exception when others then
  raise warning 'ensaio_natal manual guarda: %', sqlerrm;
  return null;
end $$;

create or replace function public._ensaio_natal_interceptar(p_conversa uuid)
returns text language plpgsql security definer set search_path to 'public' as $function$
declare g text := public._ensaio_natal_manual_guarda(p_conversa);
begin
  if g = 'loja' then return null; end if;      -- assunto de loja: atendimento normal, sem o robô automático do ensaio
  if g is not null then return g; end if;
  return coalesce(public._ensaio_natal_paga_interceptar(p_conversa), public._ensaio_natal_interceptar_gratis(p_conversa),
                  public._ensaio_natal_lembrar(p_conversa));
end $function$;

-- só o robô (service_role) e o banco chamam estas; anon/authenticated nunca
revoke all on function public.ensaio_natal_proximo(boolean, boolean) from public, anon, authenticated;
revoke all on function public._ensaio_natal_manual_guarda(uuid) from public, anon, authenticated;
grant execute on function public.ensaio_natal_proximo(boolean, boolean) to service_role;
grant execute on function public.ensaio_natal_manual_foto(uuid, text, jsonb) to service_role;
grant execute on function public.ensaio_natal_manual_concluir(uuid, text) to service_role;
