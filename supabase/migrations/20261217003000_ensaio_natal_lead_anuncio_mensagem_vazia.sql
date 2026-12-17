-- 17/12 (Claudete, 1º lead do anúncio, 8h42): o "ENSAIO" do anúncio chegou VAZIO (WhatsApp, erro 131060
-- "This message is unavailable", sem texto e sem referral). O robô mandou as boas-vindas padrão e o
-- "Queria uma assim com meu pet" seguinte foi pra IA (falou de ração), porque só "ensaio/foto de Natal/
-- retrato de Natal" disparavam o ensaio.
-- Correções:
--  1) frases de pedido do ensaio mais largas (testado: 0 falso positivo nas mensagens de 60 dias);
--  2) conversa que COMEÇOU com mensagem vazia 131060 nos últimos 30 min, até 23/12: a 1ª mensagem
--     do cliente (a vazia ou a seguinte) já recebe o ensaio;
--  3) boas-vindas não sai pra 1ª mensagem vazia 131060 até 23/12 (o ensaio responde no lugar).

create or replace function public._ensaio_natal_pedido_texto(p_txt text)
returns boolean language sql immutable as $$
  select lower(coalesce(p_txt, '')) ~ 'foto de natal|ensaio|retrato|natal.{0,30}(foto|pet|cachorr|gat|dog)|(foto|imagem|pet|cachorr|gat).{0,30}natal|(assim|dessas?|essa|igual) com (o |a )?(meu|minha|minhas|meus)'
$$;

-- conversa que começou com a mensagem vazia (131060) há menos de 30 min e o cliente ainda não falou do ensaio
create or replace function public._ensaio_natal_lead_vazio(p_conversa uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select (now() at time zone 'America/Sao_Paulo')::date <= date '2026-12-23'
     and exists (
       select 1 from (
         select m.metadata, m.created_at from mensagens m
          where m.conversa_id = p_conversa and m.created_at > now() - interval '14 days'
          order by m.created_at limit 1) f
        where f.metadata->'whatsapp'->'errors'->0->>'code' = '131060'
          and f.created_at > now() - interval '30 minutes')
$$;

create or replace function public.whatsapp_atendente_boas_vindas(p_mensagem_id uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v_cv conversas; v_p whatsapp_plantao; v_msg mensagens;
begin
  select * into v_msg from mensagens where id = p_mensagem_id;
  if not found then return null; end if;
  select * into v_cv from conversas where id = v_msg.conversa_id;
  select * into v_p from whatsapp_plantao where empresa_id = v_cv.empresa_id;
  if not found or not v_p.boas_vindas_ativa or v_p.modo = 'desligado' or coalesce(v_p.boas_vindas_texto, '') = '' then return null; end if;
  if public._whatsapp_nao_atender(v_cv.empresa_id, v_cv.telefone) is not null then return null; end if;
  if coalesce(v_cv.estado, '') = 'atendente' then return null; end if;
  -- já houve conversa (qualquer mensagem antes desta) nos últimos 14 dias: sem boas-vindas
  if exists (select 1 from mensagens m where m.conversa_id = v_cv.id and m.id <> v_msg.id
               and m.created_at > v_msg.created_at - interval '14 days' and m.created_at <= v_msg.created_at) then return null; end if;
  -- 17/12: 1ª mensagem vazia (131060) no período do anúncio do ensaio: quem responde é o ensaio
  if v_msg.metadata->'whatsapp'->'errors'->0->>'code' = '131060'
     and (now() at time zone 'America/Sao_Paulo')::date <= date '2026-12-23' then return null; end if;
  return jsonb_build_object('texto', v_p.boas_vindas_texto);
end $function$;

create or replace function public._ensaio_natal_interceptar_gratis(p_conversa uuid)
 returns text
 language plpgsql
 security definer
 set search_path to 'public'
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

  -- foto e nome mandados em sequência: o atendente só processa a última mensagem;
  -- então, se a última não é foto, pega a foto mais recente desde que o ensaio pediu a foto.
  if v_e.status = 'aguardando_foto' and v_m.tipo <> 'image' then
    declare v_img mensagens%rowtype;
    begin
      select * into v_img from mensagens
       where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image'
         and created_at >= v_e.updated_at - interval '5 seconds'
       order by created_at desc limit 1;
      if found then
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
