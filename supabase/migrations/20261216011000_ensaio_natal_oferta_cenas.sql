-- Ensaio de Natal (16/12, Lucas):
-- 1) oferta vira LISTA: pacote 3 fotos ou 1 foto escolhendo a cena (com a família, lareira, Papai Noel);
--    antes da lista vai uma foto de EXEMPLO com família (pessoas fictícias), em _ensaio_natal_exemplo_link().
-- 2) quem pede "foto de Natal"/"ensaio" SEM pedido também pode comprar (antes só recebia o convite pra pedir).
-- 3) foto avulsa "com a família" pede a foto das pessoas, como o pacote.

alter table ensaio_natal add column if not exists cena text;

create or replace function public._ensaio_natal_exemplo_link()
returns text language sql stable as $f$ select null::text $f$;

create or replace function public._ensaio_natal_oferta(p_pet text)
returns jsonb language sql immutable
as $function$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object('type', 'list',
    'body', jsonb_build_object('text',
      case when p_pet is not null then
        'Gostou? 😍 Agora dá pra fazer um *ensaio de estúdio* de *' || p_pet || E'* — inclusive *com você e a família* junto, como no exemplo aí em cima 👆\n\n'
      else
        E'🎄 *Ensaio de Natal do seu pet*: retrato de estúdio feito a partir de 1 foto dele — dá até pra sair *com você e a família* junto, como no exemplo aí em cima 👆\n\n'
      end ||
      E'Sem a marca da loja (só uma assinatura discreta). Pedidos até 23/12, entrega antes do Natal.\n\nEscolhe aqui embaixo 👇'),
    'action', jsonb_build_object('button', 'Ver opções', 'sections', jsonb_build_array(jsonb_build_object(
      'title', 'Ensaio de Natal',
      'rows', jsonb_build_array(
        jsonb_build_object('id', 'ensaio_pacote', 'title', 'Pacote 3 fotos R$ 19,90', 'description', 'Com a família + lareira + Papai Noel (sai R$ 6,63 cada)'),
        jsonb_build_object('id', 'ensaio_avulsa_tutor', 'title', 'Com a família R$ 9,90', 'description', '1 foto: você (ou a família) junto com o pet'),
        jsonb_build_object('id', 'ensaio_avulsa_cenario', 'title', 'Lareira R$ 9,90', 'description', '1 foto: retrato de estúdio na lareira'),
        jsonb_build_object('id', 'ensaio_avulsa_noel', 'title', 'Papai Noel R$ 9,90', 'description', '1 foto: o pet com o Papai Noel'),
        jsonb_build_object('id', 'ensaio_nao_paga', 'title', 'Não, obrigado')))))));
$function$;

-- foto de exemplo (se houver) e, 4 s depois, a lista
create or replace function public._ensaio_natal_enviar_oferta(p_empresa uuid, p_conversa uuid, p_tel text, p_pet text, p_atraso integer default 0)
returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_link text := _ensaio_natal_exemplo_link();
begin
  if v_link is not null then
    perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v_link, 'caption', 'Exemplo do ensaio com a família 🎄')), p_atraso);
  end if;
  perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, _ensaio_natal_oferta(p_pet), p_atraso + 4);
end $function$;

create or replace function public._ensaio_natal_paga_proximo_passo(p_id uuid)
returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; v_tutor boolean;
begin
  select * into v from ensaio_natal where id = p_id;
  v_tutor := v.tipo = 'pacote' or v.cena = 'tutor';
  update ensaio_natal set status = case when v_tutor then 'aguardando_tutor' else 'na_fila' end, updated_at = now() where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    case when v_tutor
      then E'Agora me manda *1 foto de vocês* (de frente e bem iluminada): pode ser só você ou a família toda junta 📸'
      else 'Perfeito! 🎄 Em alguns minutos te mando a foto de *' || coalesce(v.pet_nome, 'seu pet') || '*' end));
end $function$;

create or replace function public.ensaio_natal_proximo()
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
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

-- trocas pontuais nas funções grandes (falha se o trecho não existir)
do $do$
declare d text; o text;
  procedure_troca text[][];
begin
  -- paga_interceptar
  d := pg_get_functiondef('public._ensaio_natal_paga_interceptar'::regproc); o := d;
  foreach procedure_troca slice 1 in array array[
    array[$a$v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id',$a$,
          $a$v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'list_reply'->>'id', v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id',$a$],
    array[$a$if v_botao in ('ensaio_pacote', 'ensaio_avulsa') then$a$,
          $a$if v_botao in ('ensaio_pacote', 'ensaio_avulsa') or v_botao like 'ensaio\_avulsa\_%' then$a$],
    array[$a$telefone, tipo, status, valor)$a$, $a$telefone, tipo, status, valor, cena)$a$],
    array[$a$v_tipo, 'escolhendo_pet', v_valor);$a$,
          $a$v_tipo, 'escolhendo_pet', v_valor, case when v_botao like 'ensaio\_avulsa\_%' then substr(v_botao, 15) when v_botao = 'ensaio_avulsa' then 'cenario' end);$a$],
    array[$a$and tipo = 'pacote' and status = 'aguardando_tutor'$a$, $a$and status = 'aguardando_tutor'$a$],
    array[$a$'Recebi! 📸 Em alguns minutos te mando as 3 fotos de *'$a$,
          $a$'Recebi! 📸 Em alguns minutos te mando ' || case when p.tipo = 'pacote' then 'as 3 fotos' else 'a foto' end || ' de *'$a$]
  ] loop
    if position(procedure_troca[1] in d) = 0 then raise exception 'trecho não achado (paga): %', procedure_troca[1]; end if;
    d := replace(d, procedure_troca[1], procedure_troca[2]);
  end loop;
  execute d;

  -- interceptar_gratis: entrada sem pedido oferece a compra; aceita "ensaio" sozinho
  d := pg_get_functiondef('public._ensaio_natal_interceptar_gratis'::regproc);
  foreach procedure_troca slice 1 in array array[
    array[$a$if v_txt !~ 'foto de natal|ensaio de natal|retrato de natal' then return null; end if;$a$,
          $a$if v_txt !~ 'foto de natal|ensaio|retrato de natal' then return null; end if;$a$],
    array[$a$Faz seu pedido pelo site ou por aqui mesmo, e depois é só me mandar a foto do seu pet 📸\n👉 deliverypetexpress.com.br/loja/delivery-pet'));
      return 'ensaio_natal';$a$,
          $a$Faz seu pedido pelo site ou por aqui mesmo, e depois é só me mandar a foto do seu pet 📸\n👉 deliverypetexpress.com.br/loja/delivery-pet\n\nOu, se preferir, dá pra *comprar o ensaio* agora mesmo 👇'));
      perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, null, 2);
      return 'ensaio_natal';$a$]
  ] loop
    if position(procedure_troca[1] in d) = 0 then raise exception 'trecho não achado (gratis): %', procedure_troca[1]; end if;
    d := replace(d, procedure_troca[1], procedure_troca[2]);
  end loop;
  execute d;

  -- concluir: oferta com a foto de exemplo
  d := pg_get_functiondef('public.ensaio_natal_concluir'::regproc);
  o := $a$perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_oferta(v.pet_nome), 60);$a$;
  if position(o in d) = 0 then raise exception 'trecho não achado (concluir)'; end if;
  execute replace(d, o, $a$perform _ensaio_natal_enviar_oferta(v.empresa_id, v.conversa_id, v.telefone, v.pet_nome, 60);$a$);
end $do$;
