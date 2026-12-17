-- Ensaio manual: numeração e nome das fotos POR ENSAIO (Lucas, 17/12, Nala).
-- Só os 6 cenários → número fixo de 1 a 6 (o mesmo da lista automática).
-- Com pose sob medida → numera 1, 2, 3… na ordem: resultados.ordem (se houver), depois os cenários padrão,
-- depois as outras poses em ordem alfabética. Nome: resultados.nomes->>estilo (ex.: "Rostinho colado"),
-- senão o nome do cenário, senão o estilo com inicial maiúscula.
create or replace function public._ensaio_natal_manual_rotulos(p_res jsonb)
returns jsonb language sql immutable as $$
  with est as (
    select distinct k from (
      select jsonb_object_keys(case when jsonb_typeof(p_res->'fotos') = 'object' then p_res->'fotos' else '{}' end) k
      union all select jsonb_array_elements_text(case when jsonb_typeof(p_res->'pendentes') = 'array' then p_res->'pendentes' else '[]' end)
    ) x
  ), info as (
    select k, _ensaio_natal_manual_cena(k) c,
           (select o from jsonb_array_elements_text(case when jsonb_typeof(p_res->'ordem') = 'array' then p_res->'ordem' else '[]' end)
              with ordinality t(v, o) where v = k) pos
      from est
  ), sob as (select exists (select 1 from info where k not in ('tutor', 'cenario', 'noel', 'pijama', 'treno', 'gorro')) tem)
  select coalesce(jsonb_object_agg(k, jsonb_build_object(
           'n', case when (select tem from sob) then rn else (c->>'n')::int end,
           'nome', coalesce(p_res->'nomes'->>k, c->>'nome'))), '{}')
    from (select k, c, row_number() over (order by pos nulls last,
                 case when k in ('tutor', 'cenario', 'noel', 'pijama', 'treno', 'gorro') then (c->>'n')::int else 99 end, k) rn
            from info) r
$$;

create or replace function public.ensaio_natal_manual_enviar_previas(p_id uuid, p_estilos text[], p_com_texto boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; e text; c jsonb; f jsonb; v_n int := 0; v_rot jsonb;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() for update;
  if not found then raise exception 'ensaio não encontrado'; end if;
  if v.conversa_id is null then raise exception 'Esse número não tem conversa no WhatsApp da loja: baixe as fotos e mande pelo seu WhatsApp'; end if;
  if not exists (select 1 from mensagens where conversa_id = v.conversa_id and direcao = 'incoming' and created_at > now() - interval '23 hours') then
    raise exception 'O cliente não escreve há mais de 23 h (o WhatsApp bloqueia): peça pra ele mandar uma mensagem e tente de novo';
  end if;
  v_rot := _ensaio_natal_manual_rotulos(v.resultados);
  for e in select x from unnest(p_estilos) x order by (v_rot->x->>'n')::int loop
    c := v_rot->e; f := v.resultados->'fotos'->e;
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

create or replace function public.ensaio_natal_manual_cobrar(p_id uuid, p_estilos text[], p_valor numeric default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; v_est text[]; v_valor numeric; v_lista text; v_rot jsonb;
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
  v_rot := _ensaio_natal_manual_rotulos(v.resultados);
  select array_agg(x order by (v_rot->x->>'n')::int) into v_est
    from (select distinct x from unnest(p_estilos) x) t where v.resultados->'fotos'->x->>'limpa_link' is not null;
  if v_est is null then raise exception 'escolha pelo menos 1 foto pronta'; end if;
  v_valor := coalesce(p_valor, _ensaio_natal_manual_valor(array_length(v_est, 1)));
  if v_valor < 1 or v_valor > 500 then raise exception 'Valor inválido'; end if;
  select string_agg('*' || (v_rot->x->>'n') || '* ' || (v_rot->x->>'nome'), E'\n' order by (v_rot->x->>'n')::int) into v_lista from unnest(v_est) x;
  update ensaio_natal set status = 'aguardando_pix', valor = v_valor, mp_payment_id = null, pix_qr = null, erro = null, updated_at = now(),
         resultados = jsonb_set(resultados, '{escolhidas}', to_jsonb(v_est))
   where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    E'Fechado! 🎄 ' || case when array_length(v_est, 1) = 1 then 'Sua foto' else 'Suas fotos' end || E':\n' || v_lista ||
    E'\n\nJá te mando o Pix 👇'));
  return jsonb_build_object('ok', true, 'valor', v_valor, 'qtd', array_length(v_est, 1));
end $$;

-- Nala (já cobrada à mão com estes nomes e números)
update ensaio_natal set resultados = resultados || '{"ordem": ["rosto", "deitadas"], "nomes": {"rosto": "Rostinho colado", "deitadas": "Deitadinhas no jardim"}}'
 where id = '3175ef8b-1cfb-47e1-9502-2ce4f3aa34f6';
