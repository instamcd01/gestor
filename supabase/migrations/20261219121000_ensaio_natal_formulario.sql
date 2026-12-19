-- Ensaio de Natal grátis por FORMULÁRIO (Lucas, 19/12): ao tocar em "Quero", o cliente recebe um botão com link
-- pessoal pro site (/natal/ensaio/<token>), onde escolhe quantos pets (1 a 3) e manda nome + foto de cada um.
-- Motivo: Fabiana mandou 3 fotos de 2 gatos + "O rajado é Vitor e a clara é Valentina"; pela conversa o robô
-- pegou a última foto (o Vitor) e escreveu "Valentina". O formulário tira a adivinhação.
-- A conversa continua valendo pra quem mandar 1 foto direto no chat; se chegarem 2+ fotos ou 2+ nomes, o robô
-- manda o link em vez de escolher sozinho. Vários pets no grátis = todos juntos na MESMA foto (até 3).

alter table ensaio_natal add column if not exists form_token text;
create unique index if not exists ensaio_natal_form_token_uk on ensaio_natal (form_token) where form_token is not null;

-- endereço do site da loja (domínio próprio principal; senão o da plataforma)
create or replace function public._ensaio_natal_site(p_empresa uuid)
 returns text language sql stable security definer set search_path to 'public'
as $function$
  select coalesce((select 'https://' || d.dominio_customizado from catalogo_dominios_publico d
                    where d.catalogo_slug = e.catalogo_slug order by d.principal desc limit 1),
                  'https://inari.lukz.com.br/loja/' || e.catalogo_slug)
    from empresas e where e.id = p_empresa
$function$;

-- manda o botão do formulário pro ensaio grátis mais recente do telefone (cria o token na 1ª vez)
create or replace function public._ensaio_natal_enviar_form(p_empresa uuid, p_tel text, p_intro text default null)
 returns boolean language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; v_tok text;
begin
  select * into v from ensaio_natal where empresa_id = p_empresa and tipo = 'gratis' and right(telefone, 9) = right(p_tel, 9)
   order by updated_at desc limit 1 for update;
  if not found then return false; end if;
  v_tok := coalesce(v.form_token, replace(gen_random_uuid()::text, '-', ''));
  update ensaio_natal set form_token = v_tok, status = case when status in ('convidado', 'aguardando_nome') then 'aguardando_foto' else status end,
         pet_nome = case when status in ('convidado', 'aguardando_foto', 'aguardando_nome') then null else pet_nome end,
         resultados = coalesce(resultados, '{}'::jsonb) || jsonb_build_object('form_enviado_em', clock_timestamp()), updated_at = now()
   where id = v.id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'interactive',
    'interactive', jsonb_build_object('type', 'cta_url',
      'body', jsonb_build_object('text', coalesce(p_intro, 'Oba! 🎄') ||
        E'\n\nToca no botão e me manda a *foto* e o *nome* do seu pet.\n\nTem mais de um? Dá pra colocar *até 3 juntos* na mesma foto 🐾'),
      'action', jsonb_build_object('name', 'cta_url', 'parameters', jsonb_build_object(
        'display_text', 'Mandar a foto', 'url', _ensaio_natal_site(v.empresa_id) || '/natal/ensaio/' || v_tok)))));
  return true;
end $function$;

-- leitura da página (só o servidor do site, com a service role)
create or replace function public.ensaio_natal_form_ler(p_token text)
 returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  select jsonb_build_object('ok', true, 'status', e.status, 'pet_nome', e.pet_nome,
           'pode_enviar', e.status in ('convidado', 'aguardando_foto', 'aguardando_nome', 'revisar', 'erro')
                          and now() < timestamptz '2026-12-24 23:59:00-03',
           'loja', emp.nome)
    from ensaio_natal e join empresas emp on emp.id = e.empresa_id
   where e.form_token = p_token and length(p_token) >= 20 and e.tipo = 'gratis'
$function$;

-- recebe o formulário: p_pets = [{"nome": "Vitor", "foto_b64": "..."}] (1 a 3, jpeg em base64 sem o prefixo data:)
create or replace function public.ensaio_natal_form_enviar(p_token text, p_pets jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; n int; v_nomes text[]; v_nome text; v_extra jsonb; i int;
begin
  if length(coalesce(p_token, '')) < 20 then return jsonb_build_object('ok', false, 'erro', 'link inválido'); end if;
  select * into v from ensaio_natal where form_token = p_token and tipo = 'gratis' for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'link inválido'); end if;
  if v.status not in ('convidado', 'aguardando_foto', 'aguardando_nome', 'revisar', 'erro') then
    return jsonb_build_object('ok', false, 'erro', 'ja_recebido', 'status', v.status);
  end if;
  n := coalesce(jsonb_array_length(case when jsonb_typeof(p_pets) = 'array' then p_pets end), 0);
  if n < 1 or n > 3 then return jsonb_build_object('ok', false, 'erro', 'Escolha de 1 a 3 pets'); end if;
  for i in 0 .. n - 1 loop
    v_nome := initcap(trim(regexp_replace(coalesce(p_pets->i->>'nome', ''), '\s+', ' ', 'g')));
    if length(v_nome) < 2 or length(v_nome) > 20 then return jsonb_build_object('ok', false, 'erro', 'Confira o nome do pet ' || (i + 1)); end if;
    if length(coalesce(p_pets->i->>'foto_b64', '')) < 5000 then return jsonb_build_object('ok', false, 'erro', 'Falta a foto do pet ' || (i + 1)); end if;
    v_nomes := v_nomes || v_nome;
  end loop;
  v_nome := case n when 1 then v_nomes[1] when 2 then v_nomes[1] || ' e ' || v_nomes[2]
                   else v_nomes[1] || ', ' || v_nomes[2] || ' e ' || v_nomes[3] end;
  select case when n > 1 then jsonb_agg(p_pets->k->>'foto_b64' order by k) end into v_extra from generate_series(1, n - 1) k;
  update ensaio_natal set pet_nome = v_nome, foto_b64 = p_pets->0->>'foto_b64', foto_media_id = 'form', foto_b64_media = 'form',
         foto_mensagem_id = null, pets_extra = v_extra, foto_em = now(), status = 'na_fila', tentativas = 0, erro = null,
         resultado_path = null, updated_at = now(),
         resultados = (coalesce(resultados, '{}'::jsonb) - 'segurado_link') || jsonb_build_object('form_pets', to_jsonb(v_nomes), 'form_recebido_em', now())
   where id = v.id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    'Recebi! 🎄 Em alguns minutos te mando aqui o retrato de Natal ' ||
    case when n = 1 then 'do(a) *' || v_nome || '*' else 'de *' || v_nome || '* juntinhos' end || ' 🐾'));
  return jsonb_build_object('ok', true, 'pet_nome', v_nome);
end $function$;

revoke all on function public._ensaio_natal_site(uuid) from public, anon, authenticated;
revoke all on function public._ensaio_natal_enviar_form(uuid, text, text) from public, anon, authenticated;
revoke all on function public.ensaio_natal_form_ler(text) from public, anon, authenticated;
revoke all on function public.ensaio_natal_form_enviar(text, jsonb) from public, anon, authenticated;
grant execute on function public.ensaio_natal_form_ler(text) to service_role;
grant execute on function public.ensaio_natal_form_enviar(text, jsonb) to service_role;

-- robô: o grátis também recebe as fotos dos outros pets (pets_extra)
do $$
declare d text := pg_get_functiondef('public.ensaio_natal_proximo(boolean, boolean)'::regprocedure);
begin
  if position($q$'pets_extra', case when v.tipo = 'manual' then v.pets_extra end$q$ in d) = 0 then raise exception 'proximo: trecho não encontrado'; end if;
  execute replace(d, $q$'pets_extra', case when v.tipo = 'manual' then v.pets_extra end$q$,
                     $q$'pets_extra', case when v.tipo in ('manual', 'gratis') then v.pets_extra end$q$);
end $$;

-- conversa: "Quero" (e "foto de Natal" de quem tem pedido) manda o botão do formulário; 2+ fotos ou 2+ nomes também
do $$
declare d text := pg_get_functiondef('public._ensaio_natal_interceptar_gratis(uuid)'::regprocedure); n int;
begin
  select count(*) into n from regexp_matches(d, $q$perform _ensaio_natal_enviar\(v_cv\.empresa_id, p_conversa, v_tel, _ensaio_natal_texto\(\s*E'Oba! 🎄 Me manda \*1 foto do seu pet\*[^']*'\)\);$q$, 'g');
  if n <> 2 then raise exception 'interceptar: esperava 2 convites de foto, achei %', n; end if;
  d := regexp_replace(d, $q$perform _ensaio_natal_enviar\(v_cv\.empresa_id, p_conversa, v_tel, _ensaio_natal_texto\(\s*E'Oba! 🎄 Me manda \*1 foto do seu pet\*[^']*'\)\);$q$,
                      $q$perform _ensaio_natal_enviar_form(v_cv.empresa_id, v_tel);$q$, 'g');
  if position('  if v_e.status = ''aguardando_foto'' then' in d) = 0 then raise exception 'interceptar: bloco aguardando_foto não encontrado'; end if;
  d := replace(d, '  if v_e.status = ''aguardando_foto'' then',
$q$  -- 19/12 (Fabiana): várias fotos ou vários nomes = vários pets → manda o formulário em vez de adivinhar (1x por leva)
  if v_e.tipo = 'gratis' and v_e.status in ('aguardando_foto', 'aguardando_nome') then
    declare v_ult timestamptz; v_qtd int;
    begin
      select count(*), max(created_at) into v_qtd, v_ult from mensagens
       where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image'
         and created_at >= coalesce(v_e.foto_em - interval '2 minutes', v_e.updated_at - interval '5 seconds');
      if (v_qtd >= 2 and coalesce((v_e.resultados->>'form_enviado_em')::timestamptz, '-infinity') < v_ult)
         or (v_m.tipo = 'text' and v_e.status = 'aguardando_nome' and v_e.pet_nome is null
             and v_txt ~ '(\S\s+e\s+\S|,|\s&\s)' and length(v_txt) <= 60
             and coalesce((v_e.resultados->>'form_enviado_em')::timestamptz, '-infinity') < now() - interval '10 minutes') then
        perform _ensaio_natal_enviar_form(v_cv.empresa_id, v_tel, 'Que lindos! 😍 Pra eu não trocar ninguém de lugar:');
        return 'ensaio_natal';
      end if;
    end;
  end if;

  if v_e.status = 'aguardando_foto' then$q$);
  execute d;
end $$;

-- lembrete: quem já recebeu o formulário é lembrado do botão, não da foto no chat
do $$
declare d text := pg_get_functiondef('public._ensaio_natal_lembrar(uuid)'::regprocedure);
  a text := $q$when r.status = 'aguardando_foto' then '👉 Pra eu fazer, me manda$q$;
begin
  if position(a in d) = 0 then raise exception 'lembrar: trecho não encontrado'; end if;
  execute replace(d, a, $q$when r.status = 'aguardando_foto' and r.form_token is not null then '👉 É só tocar no botão *Mandar a foto* aqui em cima e preencher o nome e a foto ' || case when v_pet is null then 'do seu pet' else 'de *' || v_pet || '*' end || ' 📸'
    $q$ || a);
end $$;

-- cadastro do pet: com vários pets, um pet por nome (antes viraria um pet "Vitor E Valentina");
-- a foto enviada pelo robô é a do 1º pet. Manual com vários pets sem a lista de nomes: não cadastra.
create or replace function public.ensaio_natal_salvar_pet(p_id uuid, p_foto_path text, p_foto_link text, p_retratos text[] DEFAULT NULL::text[])
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
declare
  v ensaio_natal%rowtype;
  v_cliente uuid;
  v_pet uuid;
  v_primeiro uuid;
  v_nome text;
  v_nomes text[];
  v_info jsonb;
  i int;
begin
  select * into v from ensaio_natal where id = p_id;
  if not found or nullif(trim(coalesce(v.pet_nome, '')), '') is null then return null; end if;
  if jsonb_array_length(coalesce(v.resultados->'form_pets', '[]')) > 0 then
    v_nomes := array(select initcap(trim(x)) from jsonb_array_elements_text(v.resultados->'form_pets') x);
  elsif v.pets_extra is not null then
    return null;
  else
    v_nomes := array[initcap(trim(v.pet_nome))];
  end if;

  v_cliente := v.cliente_id;
  if v_cliente is null or not exists (select 1 from clientes where id = v_cliente and deleted_at is null) then
    select c.id into v_cliente from clientes c
     where c.empresa_id = v.empresa_id and c.deleted_at is null
       and right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 9) = right(v.telefone, 9)
     order by c.updated_at desc nulls last limit 1;
  end if;
  if v_cliente is null then return null; end if;

  for i in 1 .. array_length(v_nomes, 1) loop
    v_nome := v_nomes[i];
    v_pet := null;
    v_info := jsonb_build_object('ensaio_id', v.id, 'tipo', v.tipo, 'foto_path', case when i = 1 then p_foto_path end,
                                 'retratos', coalesce(to_jsonb(p_retratos), '[]'::jsonb), 'em', now());
    select id into v_pet from pets
     where cliente_id = v_cliente and lower(trim(coalesce(nome, ''))) = lower(v_nome)
     order by created_at limit 1;
    if v_pet is null then
      insert into pets (cliente_id, nome, imagem_url, metadata)
      values (v_cliente, v_nome, case when i = 1 then p_foto_link end,
              jsonb_build_object('origem', 'ensaio_natal_2026', 'ensaio_natal', jsonb_build_array(v_info)))
      returning id into v_pet;
    else
      update pets set
        imagem_url = case when coalesce(imagem_url, '') = '' and i = 1 then p_foto_link else imagem_url end,
        metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('ensaio_natal',
                     coalesce(metadata->'ensaio_natal', '[]'::jsonb) || jsonb_build_array(v_info)),
        updated_at = now()
       where id = v_pet;
    end if;
    v_primeiro := coalesce(v_primeiro, v_pet);
  end loop;

  update ensaio_natal set pet_id = v_primeiro, cliente_id = coalesce(cliente_id, v_cliente) where id = p_id;
  return v_primeiro;
end $function$;
