-- Ensaio de Natal (decisão do Lucas, 16/12): a oferta vira
--   • 1 foto R$ 9,90 → abre uma 2ª lista pra escolher o cenário entre os 6
--   • Pacote 3 fotos R$ 19,90 (com a família, lareira, Papai Noel)
--   • Pacote 6 fotos R$ 34,90 (as 3 + pijama em família, trenó na neve, foto de perfil de gorro)  → tipo 'completo'
-- A foto de exemplo passa a mostrar os 6 cenários. Pijama, como "com a família", pede 1 foto do cliente.

alter table ensaio_natal drop constraint ensaio_natal_tipo_check;
alter table ensaio_natal add constraint ensaio_natal_tipo_check check (tipo = any (array['gratis', 'avulsa', 'pacote', 'completo']));

-- imagem com os 6 cenários (link assinado por 1 ano)
create or replace function public._ensaio_natal_exemplo_link()
 returns text language sql stable
as $function$ select 'https://dwswpwxnzjgoohucngbb.supabase.co/storage/v1/object/sign/ensaio-natal/exemplo/exemplo-6-cenarios.jpg?token=eyJraWQiOiIyNzk0OWY5NC03YzU1LTQ2NmQtYjg3OS1lYWZkYzJkZjU2OGIiLCJhbGciOiJIUzI1NiJ9.eyJ1cmwiOiJlbnNhaW8tbmF0YWwvZXhlbXBsby9leGVtcGxvLTYtY2VuYXJpb3MuanBnIiwic2NvcGUiOiJkb3dubG9hZCIsImlhdCI6MTc5NzQzMzIzMiwiZXhwIjoxODI4OTY5MjMyfQ.jOLaTmSpQWoDfBsjuki4VJ6wFZY0yTOOVSM_D3DxMaw'::text $function$;

create or replace function public._ensaio_natal_oferta(p_pet text)
 returns jsonb language sql immutable
as $function$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object('type', 'list',
    'body', jsonb_build_object('text',
      case when p_pet is not null then
        'Gostou? 😍 Agora dá pra fazer um *ensaio de estúdio* de *' || p_pet || E'* — inclusive *com você e a família* junto, como no exemplo abaixo.\n\nVocê recebe em minutos.\n\nEscolhe aqui embaixo 👇'
      else
        E'🎄 *Ensaio de Natal do seu pet*: retrato de estúdio feito a partir de 1 foto dele — dá até pra sair *com você e a família* junto, como no exemplo abaixo.\n\nVocê recebe em minutos.\n\n🎁 Quem pede na Delivery Pet ganha 1 de presente.\n\nEscolhe aqui embaixo 👇'
      end),
    'action', jsonb_build_object('button', 'Ver opções', 'sections', jsonb_build_array(jsonb_build_object(
      'title', 'Ensaio de Natal',
      'rows', jsonb_build_array(
        jsonb_build_object('id', 'ensaio_avulsa', 'title', '1 foto R$ 9,90', 'description', 'Você escolhe o cenário (6 opções)'),
        jsonb_build_object('id', 'ensaio_pacote', 'title', 'Pacote 3 fotos R$ 19,90', 'description', 'Com a família + lareira + Papai Noel (sai R$ 6,63 cada)'),
        jsonb_build_object('id', 'ensaio_completo', 'title', 'Pacote 6 fotos R$ 34,90', 'description', 'Os 6 cenários do exemplo (sai R$ 5,82 cada)'),
        jsonb_build_object('id', 'ensaio_nao_paga', 'title', 'Não, obrigado')))))));
$function$;

-- 2ª lista: escolha do cenário da foto avulsa
create or replace function public._ensaio_natal_cenas()
 returns jsonb language sql immutable
as $function$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object('type', 'list',
    'body', jsonb_build_object('text', E'Qual cenário você quer? 🎄\n\nSão os 6 do exemplo. A foto sai por *R$ 9,90*.'),
    'action', jsonb_build_object('button', 'Ver cenários', 'sections', jsonb_build_array(jsonb_build_object(
      'title', 'Cenários',
      'rows', jsonb_build_array(
        jsonb_build_object('id', 'ensaio_cena_tutor', 'title', 'Com a família', 'description', 'Você (ou a família) junto com o pet — pede 1 foto sua'),
        jsonb_build_object('id', 'ensaio_cena_cenario', 'title', 'Na lareira', 'description', 'Retrato de estúdio na frente da lareira'),
        jsonb_build_object('id', 'ensaio_cena_noel', 'title', 'Papai Noel', 'description', 'O pet junto com o Papai Noel'),
        jsonb_build_object('id', 'ensaio_cena_pijama', 'title', 'Pijama em família', 'description', 'Vocês de pijama de Natal com o pet — pede 1 foto sua'),
        jsonb_build_object('id', 'ensaio_cena_treno', 'title', 'Trenó na neve', 'description', 'O pet num trenó na floresta com neve'),
        jsonb_build_object('id', 'ensaio_cena_gorro', 'title', 'Foto de perfil', 'description', 'Retrato de gorro de Papai Noel, fundo vermelho')))))));
$function$;

create or replace function public._ensaio_natal_enviar_oferta(p_empresa uuid, p_conversa uuid, p_tel text, p_pet text, p_atraso integer default 0)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_link text := _ensaio_natal_exemplo_link();
begin
  perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, _ensaio_natal_oferta(p_pet), p_atraso);
  if v_link is not null then
    perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v_link, 'caption', 'Os 6 cenários do Ensaio de Natal 🎄')), p_atraso + 4);
  end if;
end $function$;

-- precisa de foto do cliente: pacote 3, pacote 6, avulsa "com a família" e avulsa "pijama"
create or replace function public._ensaio_natal_precisa_tutor(p_tipo text, p_cena text)
 returns boolean language sql immutable
as $function$ select p_tipo in ('pacote', 'completo') or coalesce(p_cena, '') in ('tutor', 'pijama') $function$;

create or replace function public._ensaio_natal_paga_proximo_passo(p_id uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; v_tutor boolean;
begin
  select * into v from ensaio_natal where id = p_id;
  v_tutor := _ensaio_natal_precisa_tutor(v.tipo, v.cena);
  update ensaio_natal set status = case when v_tutor then 'aguardando_tutor' else 'na_fila' end, updated_at = now() where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    case when v_tutor
      then E'Agora me manda *1 foto de vocês* (de frente e bem iluminada): pode ser só você ou a família toda junta 📸'
      else 'Perfeito! 🎄 Em alguns minutos te mando a foto de *' || coalesce(v.pet_nome, 'seu pet') || '*' end));
end $function$;

-- fila do robô: o pacote de 6 demora mais, então só volta pra fila depois de 45 min "gerando"
create or replace function public.ensaio_natal_proximo()
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  insert into ensaio_natal_vigia (chave, em) values ('robo_visto', now())
    on conflict (chave) do update set em = excluded.em;
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and tentativas < 3
     and updated_at < now() - case when tipo = 'completo' then interval '45 minutes' else interval '15 minutes' end;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and (not _ensaio_natal_precisa_tutor(tipo, cena) or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
   order by (tipo = 'gratis'), updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64);
end $function$;

-- _ensaio_natal_paga_interceptar: troca só os trechos (função longa; o resto fica igual)
do $$
declare d text := pg_get_functiondef('public._ensaio_natal_paga_interceptar(uuid)'::regprocedure); o text;
  procedure_troca text[][] := array[
    -- "1 foto" abre a lista de cenários; o cenário escolhido vira a avulsa daquele cenário
    [$a$v_m.metadata->'whatsapp'->'button'->>'payload');
$a$, $a$v_m.metadata->'whatsapp'->'button'->>'payload');
  if v_botao = 'ensaio_avulsa' then
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_cenas());
    return 'ensaio_natal';
  end if;
  if v_botao like 'ensaio\_cena\_%' then v_botao := 'ensaio_avulsa_' || substr(v_botao, 13); end if;
$a$],
    [$a$if v_botao in ('ensaio_pacote', 'ensaio_avulsa') or$a$, $a$if v_botao in ('ensaio_pacote', 'ensaio_completo') or$a$],
    [$a$v_tipo := case v_botao when 'ensaio_pacote' then 'pacote' else 'avulsa' end;$a$,
     $a$v_tipo := case v_botao when 'ensaio_pacote' then 'pacote' when 'ensaio_completo' then 'completo' else 'avulsa' end;$a$],
    [$a$v_valor := case v_tipo when 'pacote' then 19.90 else 9.90 end;$a$,
     $a$v_valor := case v_tipo when 'pacote' then 19.90 when 'completo' then 34.90 else 9.90 end;$a$],
    [$a$case when p.tipo = 'pacote' then 'as 3 fotos' else 'a foto' end$a$,
     $a$case p.tipo when 'pacote' then 'as 3 fotos' when 'completo' then 'as 6 fotos' else 'a foto' end$a$]];
  i int;
begin
  for i in 1 .. array_length(procedure_troca, 1) loop
    o := d;
    d := replace(d, procedure_troca[i][1], procedure_troca[i][2]);
    if d = o then raise exception 'ensaio: trecho % não encontrado em _ensaio_natal_paga_interceptar', i; end if;
  end loop;
  execute d;
end $$;
