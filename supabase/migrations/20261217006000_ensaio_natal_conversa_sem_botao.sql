-- 17/12 (Claudete, lead do anúncio): cliente que não usa lista/botão travava o ensaio e dependia do Lucas.
-- 1) Oferta e cenários também com números em texto; resposta escrita ("2", "pacote", "a do gorro", "a da lareira")
--    vira o mesmo botão (_ensaio_natal_texto_botao) → Pix sozinho.
-- 2) Ensaio nunca fica calado: mensagem não entendida no meio do ensaio → repete o passo atual (_ensaio_natal_lembrar,
--    textos começam com 👉). Se de novo não entender → alerta pro Lucas (1x por 2 h) e deixa pro atendimento.
--    Várias fotos juntas → usa a que a leitura marcou como pet (tutor: a que não é pet).
-- 3) Pedido especial ("com a minha roupa country", "corpo inteiro", "de boné") → ensaio_natal.pedido_especial → robô
--    põe no fim do prompt das fotos pagas.

alter table public.ensaio_natal add column if not exists pedido_especial text;

-- Qual menu do ensaio o cliente tem na frente (última mensagem do ensaio que não é imagem, até 12 h).
create or replace function public._ensaio_natal_menu(p_conversa uuid)
returns text language sql stable security definer set search_path to 'public' as $$
  select case
           when m.conteudo ~ '^(Qual cenário|👉 Pra escolher o cenário)' then 'cenas'
           when m.conteudo ~ '^(É pra \*|👉 É pra)' then 'pet'
           when m.conteudo ~ '^👉 Pra escolher, responde' then 'oferta'
           when m.tipo = 'interactive' and m.conteudo !~ 'Presente de Natal' then 'oferta'
         end
    from (select conteudo, tipo from mensagens
           where conversa_id = p_conversa and direcao = 'outgoing' and metadata->>'origem' = 'ensaio_natal'
             and tipo <> 'image' and created_at > now() - interval '12 hours'
           order by created_at desc limit 1) m
$$;

create or replace function public._ensaio_natal_cena_texto(p_txt text)
returns text language sql immutable as $$
  select case
    when t ~ 'gorro|bon[eé]|touca|chap[eé]u|perfil' then 'gorro'
    when t ~ 'lareira' then 'cenario'
    when t ~ 'noel|papai' then 'noel'
    when t ~ 'pijama' then 'pijama'
    when t ~ 'tren[oó]|neve' then 'treno'
    when t ~ 'fam[ií]lia|comigo|com a gente|com n[oó]s|tutor|junto' then 'tutor'
  end from (select lower(coalesce(p_txt, '')) t) x
$$;

-- Resposta escrita → id do botão equivalente (null = não entendi).
create or replace function public._ensaio_natal_texto_botao(p_menu text, p_txt text, p_pet text)
returns text language plpgsql immutable as $$
declare t text := lower(trim(coalesce(p_txt, ''))); c text := _ensaio_natal_cena_texto(p_txt); n text;
begin
  n := substring(t from '^\s*([1-6])\y');
  if p_menu = 'oferta' then
    if t ~ '3 fotos|tr[eê]s fotos|as tr[eê]s|as 3\y|pacote de 3|pacote' and t !~ '6 fotos|seis' then return 'ensaio_pacote'; end if;
    if t ~ '6 fotos|seis fotos|as 6\y|as seis|todas|completo' then return 'ensaio_completo'; end if;
    if t ~ '^\s*(n[aã]o|nao)\y|agora n[aã]o' then return 'ensaio_nao_paga'; end if;
    if c is not null then return 'ensaio_cena_' || c; end if;
    if n = '1' or t ~ '1 foto|uma foto|s[oó] uma|avulsa' then return 'ensaio_avulsa'; end if;
    if n = '2' then return 'ensaio_pacote'; end if;
    if n = '3' then return 'ensaio_completo'; end if;
    return null;
  elsif p_menu = 'cenas' then
    if n is not null then return 'ensaio_cena_' || (array['tutor','cenario','noel','pijama','treno','gorro'])[n::int]; end if;
    if c is not null then return 'ensaio_cena_' || c; end if;
    return null;
  elsif p_menu = 'pet' then
    if n = '2' or t ~ 'outr[oa]' then return 'ensaio_pet_outro'; end if;
    if n = '1' or t ~ '^\s*(sim|esse|essa|ele|ela|mesmo|pra ele|pra ela|isso)\y'
       or (p_pet is not null and position(lower(p_pet) in t) > 0) then return 'ensaio_pet_mesmo'; end if;
    return null;
  end if;
  return null;
end $$;

-- Pedido especial do cliente (roupa, corpo inteiro, acessório...). Só guarda; quem interpreta é a IA da imagem.
create or replace function public._ensaio_natal_pedido_especial_texto(p_txt text)
returns boolean language sql immutable as $$
  select lower(coalesce(p_txt, '')) ~ 'roupa|corpo inteiro|inteir[ao]|bon[eé]|chap[eé]u|vestid|fantasia|country|cowboy|cowgirl|cawgil|cowgil|caub[oó]i|[oó]culos|gravata|la[cç]o\y|sentad|deitad|em p[eé]\y|fundo (azul|vermelho|branco|verde|preto|rosa)|comigo|meu marido|minha esposa|meus filhos|minha filha|meu filho'
$$;

create or replace function public.ensaio_natal_proximo(p_previa boolean default false)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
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
     and updated_at < now() - case when tipo = 'completo' then interval '45 minutes' else interval '15 minutes' end;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and (not _ensaio_natal_precisa_tutor(tipo, cena) or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
     and (p_previa or tipo <> 'previa')
   order by (tipo in ('gratis', 'previa')), updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  if v.origem_id is not null and (v.tipo in ('pacote', 'completo') or coalesce(v.cena, 'cenario') = 'cenario') then
    select * into o from ensaio_natal where id = v.origem_id and tipo = 'previa' and resultados ? 'limpa_path';
    if found then
      v_reuso := jsonb_build_object('cenario', jsonb_build_object('path', o.resultados->>'limpa_path', 'link', o.resultados->>'limpa_link'));
    end if;
  end if;
  -- pedido especial pode ter sido escrito antes de existir a linha paga (na prévia): pega o mais recente do telefone
  v_pe := coalesce(v.pedido_especial, (select e2.pedido_especial from ensaio_natal e2
            where e2.empresa_id = v.empresa_id and right(e2.telefone, 9) = right(v.telefone, 9)
              and e2.pedido_especial is not null and e2.updated_at > now() - interval '3 days'
            order by e2.updated_at desc limit 1));
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64, 'reuso', v_reuso,
    'pedido_especial', case when v.tipo in ('avulsa', 'pacote', 'completo') then v_pe end);
end $function$;

-- Oferta: o mesmo menu + os números em texto.
create or replace function public._ensaio_natal_enviar_oferta(p_empresa uuid, p_conversa uuid, p_tel text, p_pet text, p_atraso integer default 0)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_link text := _ensaio_natal_exemplo_link(); v_of jsonb := _ensaio_natal_oferta(p_pet);
begin
  v_of := jsonb_set(v_of, '{interactive,body,text}', to_jsonb((v_of#>>'{interactive,body,text}') ||
    E'\n\nOu responde aqui o número: *1* (1 foto) · *2* (3 fotos) · *3* (6 fotos)'));
  perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, v_of, p_atraso);
  if v_link is not null then
    perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v_link, 'caption', 'Os 6 cenários do Ensaio de Natal 🎄')), p_atraso + 4);
  end if;
end $function$;

create or replace function public._ensaio_natal_cenas()
 returns jsonb language sql immutable
as $function$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object('type', 'list',
    'body', jsonb_build_object('text', E'Qual cenário você quer? 🎄\n\nSão os 6 do exemplo. A foto sai por *R$ 9,90*.\n\nToca em *Ver cenários* ou responde o número:\n*1* Com a família · *2* Lareira · *3* Papai Noel · *4* Pijama · *5* Trenó · *6* Gorro'),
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

-- Melhor imagem recebida desde p_desde: pet primeiro (ou pessoa, se p_pessoa), depois a mais recente.
create or replace function public._ensaio_natal_melhor_imagem(p_conversa uuid, p_desde timestamptz, p_pessoa boolean default false)
returns uuid language sql stable security definer set search_path to 'public' as $$
  select id from mensagens
   where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image' and created_at >= p_desde
   order by case when p_pessoa then coalesce(transcricao, '') !~ '^\s*\[?(foto\]\s*)?tipo=pet'
                 else coalesce(transcricao, '') ~ '^\s*\[?(foto\]\s*)?tipo=pet' end desc,
            created_at desc, id desc
   limit 1
$$;

create or replace function public._ensaio_natal_paga_interceptar(p_conversa uuid)
 returns text language plpgsql security definer set search_path to 'public'
as $function$
declare v_cv conversas%rowtype; v_m mensagens%rowtype; v_tel text; v_botao text; v_txt text; v_nome text;
        g ensaio_natal%rowtype; p ensaio_natal%rowtype; v_tipo text; v_valor numeric; v_img mensagens%rowtype;
        v_menu text; v_ult ensaio_natal%rowtype;
begin
  select * into v_cv from conversas where id = p_conversa;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming' order by created_at desc limit 1;
  if not found then return null; end if;
  v_tel := regexp_replace(coalesce(v_cv.telefone, ''), '\D', '', 'g');
  v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'list_reply'->>'id', v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id', v_m.metadata->'whatsapp'->'button'->>'payload');

  -- 17/12: cliente que escreve em vez de tocar no botão
  if v_m.tipo = 'text' then
    v_txt := coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, '');
    select * into v_ult from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and updated_at > now() - interval '2 days' order by updated_at desc limit 1;
    if v_ult.id is not null and _ensaio_natal_pedido_especial_texto(v_txt)
       and position(lower(trim(v_txt)) in lower(coalesce(v_ult.pedido_especial, ''))) = 0 then
      update ensaio_natal set pedido_especial = left(concat_ws(' / ', pedido_especial, trim(v_txt)), 500) where id = v_ult.id;
    end if;
    if v_botao is null then
      v_menu := _ensaio_natal_menu(p_conversa);
      if v_menu is not null then
        v_botao := _ensaio_natal_texto_botao(v_menu, v_txt, (select pet_nome from ensaio_natal where empresa_id = v_cv.empresa_id
                     and right(telefone, 9) = right(v_tel, 9) and pet_nome is not null order by updated_at desc limit 1));
      end if;
    end if;
  end if;

  if v_botao = 'ensaio_avulsa' then
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_cenas());
    return 'ensaio_natal';
  end if;
  if v_botao like 'ensaio\_cena\_%' then v_botao := 'ensaio_avulsa_' || substr(v_botao, 13); end if;
  select * into g from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9) and tipo in ('gratis', 'previa') and foto_media_id is not null order by updated_at desc limit 1;

  if v_botao in ('ensaio_pacote', 'ensaio_completo') or v_botao like 'ensaio\_avulsa\_%' then
    v_tipo := case v_botao when 'ensaio_pacote' then 'pacote' when 'ensaio_completo' then 'completo' else 'avulsa' end;
    v_valor := case v_tipo when 'pacote' then 19.90 when 'completo' then 34.90 else 9.90 end;
    select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and tipo <> 'gratis' and status in ('aguardando_pix', 'aguardando_pagamento') order by updated_at desc limit 1;
    if found then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto('Já te mandei o Pix logo acima 👆 Assim que cair, eu te aviso!'));
      return 'ensaio_natal';
    end if;
    delete from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9) and status = 'escolhendo_pet';
    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, valor, cena, pedido_especial)
    values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, v_tipo, 'escolhendo_pet', v_valor,
            case when v_botao like 'ensaio\_avulsa\_%' then substr(v_botao, 15) when v_botao = 'ensaio_avulsa' then 'cenario' end,
            (select e2.pedido_especial from ensaio_natal e2 where e2.empresa_id = v_cv.empresa_id and right(e2.telefone, 9) = right(v_tel, 9)
               and e2.pedido_especial is not null and e2.updated_at > now() - interval '3 days' order by e2.updated_at desc limit 1));
    if g.pet_nome is not null and g.foto_media_id is not null then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, jsonb_build_object('type', 'interactive', 'interactive',
        jsonb_build_object('type', 'button', 'body', jsonb_build_object('text', 'É pra *' || g.pet_nome || '* ou pra outro pet? 🐾'),
          'action', jsonb_build_object('buttons', jsonb_build_array(
            jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_pet_mesmo', 'title', left('Pra ' || g.pet_nome, 20))),
            jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_pet_outro', 'title', 'Outro pet')))))));
      return 'ensaio_natal';
    end if;
    v_botao := 'ensaio_pet_outro';
  end if;

  if v_botao in ('ensaio_pet_mesmo', 'ensaio_pet_outro') then
    select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
       and status = 'escolhendo_pet' order by updated_at desc limit 1;
    if not found then return 'ensaio_natal'; end if;
    if v_botao = 'ensaio_pet_mesmo' then
      update ensaio_natal set status = 'aguardando_pix', pet_nome = g.pet_nome, foto_media_id = g.foto_media_id,
        origem_id = case when g.tipo = 'previa' then g.id end,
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

  select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
     and tipo not in ('gratis', 'previa') and status in ('aguardando_foto', 'aguardando_nome') order by updated_at desc limit 1;
  if found then
    if p.status = 'aguardando_foto' then
      select * into v_img from mensagens where id = _ensaio_natal_melhor_imagem(p_conversa, p.updated_at - interval '5 seconds');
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
         and lower(v_txt) !~ '^(ensaio|foto de natal|retrato|obrigad|valeu|ok|oi|ol[aá]|bom dia|boa (tarde|noite)|sim|n[aã]o|t[aá]|blz|beleza|kk|haha|pode|certo|show|top|perfeito|legal|aguard|espera|j[aá])' then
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

  select * into p from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
     and status = 'aguardando_tutor' order by updated_at desc limit 1;
  if found then
    select * into v_img from mensagens where id = _ensaio_natal_melhor_imagem(p_conversa, p.updated_at - interval '5 seconds', true);
    if found then
      update ensaio_natal set tutor_media_id = v_img.metadata->'whatsapp'->'image'->>'id', status = 'na_fila', updated_at = now() where id = p.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        'Recebi! 📸 Em alguns minutos te mando ' || case p.tipo when 'pacote' then 'as 3 fotos' when 'completo' then 'as 6 fotos' else 'a foto' end || ' de *' || coalesce(p.pet_nome, 'seu pet') || '* 🎄'));
      return 'ensaio_natal';
    end if;
  end if;
  return null;
exception when others then
  raise warning 'ensaio_natal paga interceptar: %', sqlerrm;
  return null;
end $function$;

-- Ensaio grátis/prévia: várias fotos juntas → usa a marcada como pet.
create or replace function public._ensaio_natal_interceptar_gratis(p_conversa uuid)
 returns text language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_cv conversas%rowtype;
  v_m mensagens%rowtype;
  v_e ensaio_natal%rowtype;
  v_tel text;
  v_txt text;
  v_botao text;
  v_nome text;
  v_pedido uuid;
begin
  select * into v_cv from conversas where id = p_conversa;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming'
   order by created_at desc limit 1;
  if not found then return null; end if;
  v_tel := regexp_replace(coalesce(v_cv.telefone, ''), '\D', '', 'g');
  v_txt := lower(trim(coalesce(nullif(v_m.metadata->'whatsapp'->'text'->>'body', ''), v_m.conteudo, '')));
  v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id',
                      v_m.metadata->'whatsapp'->'button'->>'payload');

  select * into v_e from ensaio_natal
   where empresa_id = v_cv.empresa_id and tipo in ('gratis', 'previa') and right(telefone, 9) = right(v_tel, 9)
   order by (tipo = 'previa'), updated_at desc limit 1;

  if v_e.id is null then
    if not _ensaio_natal_pedido_texto(v_txt) and not _ensaio_natal_lead_vazio(p_conversa) then return null; end if;
    v_pedido := _ensaio_natal_tem_pedido(v_cv.empresa_id, v_tel);
    if v_pedido is null and not _ensaio_natal_previa_ativa() then
      perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, null, 0);
      return 'ensaio_natal';
    end if;
    if v_pedido is null then
      insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, cena)
      values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, 'previa', 'aguardando_foto', 'cenario')
      on conflict do nothing;
      perform _ensaio_natal_convite_previa(v_cv.empresa_id, p_conversa, v_tel);
      return 'ensaio_natal';
    end if;
    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, pedido_id, status)
    values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, v_pedido, 'aguardando_foto')
    on conflict do nothing;
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
      E'Oba! 🎄 Me manda *1 foto do seu pet*, de frente e bem iluminada (dá pra ver bem o rostinho), e me diz o *nome* dele 🐾'));
    return 'ensaio_natal';
  end if;

  if v_e.status = 'enviado' and v_botao is null and _ensaio_natal_pedido_texto(v_txt)
     and _ensaio_natal_menu(p_conversa) is null
     and not exists (select 1 from ensaio_natal x where x.empresa_id = v_cv.empresa_id and right(x.telefone, 9) = right(v_tel, 9)
                       and x.tipo in ('avulsa', 'pacote', 'completo') and x.status not in ('enviado', 'recusado', 'erro')) then
    perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, v_e.pet_nome, 0);
    return 'ensaio_natal';
  end if;

  if v_e.status = 'convidado' then
    if v_botao = 'ensaio_quero' or v_txt ~ '^(quero|sim|quero!|bora|pode|claro|opa|aceito)' then
      update ensaio_natal set status = 'aguardando_foto', conversa_id = p_conversa, updated_at = now() where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        E'Oba! 🎄 Me manda *1 foto do seu pet*, de frente e bem iluminada (dá pra ver bem o rostinho), e me diz o *nome* dele 🐾'));
      return 'ensaio_natal';
    elsif v_botao = 'ensaio_nao' then
      update ensaio_natal set status = 'recusado', updated_at = now() where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        'Tudo bem! Se mudar de ideia até 23/12, é só mandar "foto de Natal" aqui 😊'));
      return 'ensaio_natal';
    end if;
    return null;
  end if;

  -- foto e nome mandados em sequência (ou várias fotos): usa a melhor foto (marcada como pet) desde que o ensaio pediu a foto.
  if v_e.status = 'aguardando_foto' then
    declare v_img mensagens%rowtype;
    begin
      select * into v_img from mensagens where id = _ensaio_natal_melhor_imagem(p_conversa, v_e.updated_at - interval '5 seconds');
      if found and v_m.tipo = 'image' then
        v_m := v_img;
      elsif found then
        update ensaio_natal set foto_media_id = v_img.metadata->'whatsapp'->'image'->>'id', foto_mensagem_id = v_img.id,
          foto_em = now(), conversa_id = p_conversa, status = 'aguardando_nome', updated_at = now()
         where id = v_e.id;
        v_e.foto_media_id := v_img.metadata->'whatsapp'->'image'->>'id';
        v_e.status := 'aguardando_nome';
      end if;
    end;
  end if;

  if v_e.status in ('aguardando_foto', 'aguardando_nome') then
    if v_m.tipo = 'image' and v_e.status = 'aguardando_foto' then
      v_nome := nullif(trim(v_m.metadata->'whatsapp'->'image'->>'caption'), '');
      if v_nome is not null and (length(v_nome) > 25 or v_nome ~ '\s\S+\s') then v_nome := null; end if;
      v_nome := coalesce(v_e.pet_nome, v_nome);
      update ensaio_natal set foto_media_id = v_m.metadata->'whatsapp'->'image'->>'id', foto_mensagem_id = v_m.id,
        foto_em = now(), pet_nome = v_nome, conversa_id = p_conversa,
        status = case when v_nome is null then 'aguardando_nome' else 'na_fila' end, updated_at = now()
       where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        case when v_nome is null then 'Que foto linda! 😍 Qual é o *nome* dele(a)? (vai escrito na foto)'
             else 'Recebi! 🎄 Em alguns minutos te mando ' || case when v_e.tipo = 'previa' then 'a *prévia* do retrato de Natal' else 'o retrato de Natal' end || ' do(a) *' || initcap(v_nome) || '*' end));
      return 'ensaio_natal';
    end if;
    v_nome := trim(regexp_replace(regexp_replace(trim(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, '')),
                 '^(o nome (dele|dela) é|o nome é|nome:?|é|ele se chama|ela se chama|se chama|chama)\s+', '', 'i'), '[!.,🐾❤️😍🥰]+$', ''));
    if v_m.tipo = 'text' and v_e.pet_nome is null and length(v_nome) between 2 and 20 and v_nome !~ '[?0-9]'
       and array_length(regexp_split_to_array(v_nome, '\s+'), 1) <= 3
       and lower(v_nome) !~ '^(ensaio|foto de natal|retrato|obrigad|valeu|ok|oi|ol[aá]|bom dia|boa (tarde|noite)|sim|n[aã]o|t[aá]|blz|beleza|kk|haha|pode|certo|show|top|perfeito|legal|aguard|espera|j[aá])' then
      v_nome := initcap(v_nome);
      update ensaio_natal set pet_nome = v_nome, updated_at = now(),
        status = case when foto_media_id is null then 'aguardando_foto' else 'na_fila' end
       where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        case when v_e.foto_media_id is null then 'Que nome lindo! Agora me manda a *foto* do(a) ' || v_nome || ' 📸'
             else 'Perfeito! 🎄 Em alguns minutos te mando ' || case when v_e.tipo = 'previa' then 'a *prévia* do retrato de Natal' else 'o retrato de Natal' end || ' do(a) *' || v_nome || '*' end));
      return 'ensaio_natal';
    end if;
  end if;
  return null;
exception when others then
  raise warning 'ensaio_natal interceptar: %', sqlerrm;
  return null;
end $function$;

-- Item 2: ninguém fica sem resposta no meio do ensaio. Repete o passo atual (1x); se de novo não entender, avisa o Lucas.
create or replace function public._ensaio_natal_lembrar(p_conversa uuid)
 returns text language plpgsql security definer set search_path to 'public'
as $function$
declare v_cv conversas%rowtype; v_m mensagens%rowtype; v_tel text; v_txt text; v_ult mensagens%rowtype;
        r ensaio_natal%rowtype; v_menu text; v_msg text; v_pet text; v_anotado boolean;
begin
  select * into v_cv from conversas where id = p_conversa;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming' order by created_at desc limit 1;
  if not found or v_m.tipo not in ('text', 'unsupported') then return null; end if;
  v_txt := lower(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, ''));
  -- assunto de loja (ração, entrega, pedido...) vai pro atendimento normal
  if v_txt ~ 'ra[cç][aã]o|petisco|areia|entrega|pedido|produto|pre[cç]o d[aeo] |tem .* (pra|para) (c[aã]o|gato|cachorro)' then return null; end if;
  select * into v_ult from mensagens where conversa_id = p_conversa and direcao = 'outgoing' and metadata->>'origem' = 'ensaio_natal'
     and tipo <> 'image' order by created_at desc limit 1;
  if not found or v_ult.created_at < now() - interval '2 hours' then return null; end if;
  v_tel := regexp_replace(coalesce(v_cv.telefone, ''), '\D', '', 'g');
  select * into r from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
     and updated_at > now() - interval '1 day' order by updated_at desc limit 1;
  v_pet := coalesce(r.pet_nome, (select pet_nome from ensaio_natal where empresa_id = v_cv.empresa_id and right(telefone, 9) = right(v_tel, 9)
             and pet_nome is not null order by updated_at desc limit 1));
  v_menu := _ensaio_natal_menu(p_conversa);

  v_msg := case
    when r.status = 'aguardando_foto' then '👉 Pra eu fazer, me manda *1 foto* ' || case when v_pet is null then 'do seu pet' else 'de *' || v_pet || '*' end || ' aqui 📸 (de frente e bem iluminada)'
    when r.status = 'aguardando_nome' then '👉 Qual é o *nome* dele(a)? É o que vai escrito na foto 🐾'
    when r.status = 'aguardando_tutor' then '👉 Agora me manda *1 foto sua* (ou da família) pra eu colocar junto ' || case when v_pet is null then 'do pet' else 'do(a) *' || v_pet || '*' end || ' 📸'
    when r.status in ('aguardando_pix', 'aguardando_pagamento') then '👉 Já te mandei o *Pix* logo acima. É só copiar o código e pagar no app do banco; assim que cair, eu começo as fotos 🎄'
    when r.status in ('na_fila', 'gerando', 'revisar') then '👉 Já estou fazendo ' || case when r.tipo in ('pacote', 'completo') then 'as fotos' else 'a foto' end || ' de *' || coalesce(v_pet, 'seu pet') || '*. Em poucos minutos chega aqui 🎄'
    when v_menu = 'pet' then '👉 É pra *' || coalesce(v_pet, 'o mesmo pet') || '*? Responde *1* (sim) ou *2* (outro pet)'
    when v_menu = 'cenas' then E'👉 Pra escolher o cenário, responde só o número:\n*1* Com a família\n*2* Na lareira\n*3* Papai Noel\n*4* Pijama em família\n*5* Trenó na neve\n*6* Gorro (foto de perfil)'
    when v_menu = 'oferta' then E'👉 Pra escolher, responde só o número:\n*1* — 1 foto (R$ 9,90), você escolhe o cenário\n*2* — 3 fotos (R$ 19,90): com você + lareira + Papai Noel\n*3* — 6 fotos (R$ 34,90)\nou *não*'
  end;
  if v_msg is null then return null; end if;

  -- já repetimos o passo e o cliente continua sem conseguir: avisa o Lucas (1x a cada 2 h) e deixa pro atendimento
  if v_ult.conteudo like '👉%' then
    if coalesce((v_cv.contexto->>'ensaio_alerta_em')::timestamptz, '-infinity') < now() - interval '2 hours' then
      update conversas set contexto = coalesce(contexto, '{}'::jsonb) || jsonb_build_object('ensaio_alerta_em', now()) where id = p_conversa;
      perform registrar_alerta_sistema('🎄 Ensaio: cliente não está conseguindo seguir',
        'Cliente …' || right(v_tel, 4) || coalesce(' (' || v_pet || ')', '') || ' escreveu "' || left(v_txt, 120)
        || '" e o robô não entendeu 2x. Etapa: ' || coalesce(r.status, v_menu, '?') || '. Dá uma olhada na conversa.');
    end if;
    return null;
  end if;

  v_anotado := v_m.tipo = 'text' and _ensaio_natal_pedido_especial_texto(v_txt);
  perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
    v_msg || case when v_anotado then E'\n\n📝 Anotei seu pedido e vou fazer do jeito que você falou.' else '' end));
  return 'ensaio_natal';
exception when others then
  raise warning 'ensaio_natal lembrar: %', sqlerrm;
  return null;
end $function$;

create or replace function public._ensaio_natal_interceptar(p_conversa uuid)
 returns text language sql security definer set search_path to 'public'
as $function$
  select coalesce(public._ensaio_natal_paga_interceptar(p_conversa), public._ensaio_natal_interceptar_gratis(p_conversa),
                  public._ensaio_natal_lembrar(p_conversa));
$function$;
