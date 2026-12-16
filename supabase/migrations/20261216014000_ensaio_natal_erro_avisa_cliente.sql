-- Ensaio de Natal (16/12): depois de 3 erros o cliente ficava sem resposta (só o Lucas era avisado).
-- Agora o cliente recebe uma mensagem e, se pagou, o alerta do Lucas destaca isso.

create or replace function public.ensaio_natal_concluir(p_id uuid, p_path text, p_link text, p_erro text default null::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('Ensaio de Natal falhou',
        'Não consegui gerar a foto de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || '): ' || left(p_erro, 200)
        || '. O cliente foi avisado. Pra tentar de novo: status na_fila e tentativas 0.');
      perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
        'Tive um probleminha pra fazer a foto de Natal ' || case when v.pet_nome is null then 'do seu pet' else 'de *' || v.pet_nome || '*' end
        || E' 😕\n\nJá passei pra equipe e te mando aqui assim que ficar pronta 🎄'));
    end if;
    return jsonb_build_object('ok', true, 'status', 'erro');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_path, gerado_em = now(), enviado_em = now(), erro = null, updated_at = now()
   where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
    'image', jsonb_build_object('link', p_link, 'caption',
      '🎄 Feliz Natal, ' || coalesce(v.pet_nome, '') || E'! Presente da Delivery Pet 🦊🧡\n\nSe postar, marca a gente: *@deliverypetrj* 📸')));
  if v.tipo = 'gratis' and now() < timestamptz '2026-12-23 23:59:00-03' and _ensaio_natal_oferta_liberada(v.telefone) then
    perform _ensaio_natal_enviar_oferta(v.empresa_id, v.conversa_id, v.telefone, v.pet_nome, 60);
  end if;
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $function$;

create or replace function public.ensaio_natal_concluir_pago(p_id uuid, p_paths text[], p_links text[], p_erro text default null::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; i int;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found or v.tipo = 'gratis' then return jsonb_build_object('ok', false); end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('💰 Ensaio de Natal PAGO falhou (cliente pagou!)',
        'Não consegui gerar as fotos de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || ', R$ '
        || replace(to_char(coalesce(v.valor, 0), 'FM990.00'), '.', ',') || '): ' || left(p_erro, 200)
        || '. O cliente foi avisado. Pra tentar de novo: status na_fila e tentativas 0.');
      perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
        'Tive um probleminha pra fazer as fotos ' || case when v.pet_nome is null then 'do seu pet' else 'de *' || v.pet_nome || '*' end
        || E' 😕\n\nSeu pagamento está certinho aqui. Já passei pra equipe e te mando as fotos assim que ficarem prontas 🎄'));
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
    '🎄 Prontinho! Feliz Natal pra você e pra *' || coalesce(v.pet_nome, 'seu pet') || E'*!\n\nObrigado por fazer o ensaio com a Delivery Pet 🧡'), 5);
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $function$;
