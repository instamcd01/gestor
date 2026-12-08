-- Auditoria da atendente 08/12 (conversas de 03/12 a 08/12): busca, receita, guarda, retorno e frete.

-- Correção de nome só é automática quando é quase certa (1 letra, letras trocadas de lugar ou marca muito presente
-- no catálogo). "Puruca" -> Purina, "vermex" -> Verde, "optivet" -> Metilvet viram pergunta, não busca.
create or replace function public._atendente_correcao_segura(p_empresa uuid, p_palavra text, p_sugestao text)
returns boolean language sql stable set search_path = public, extensions as $f$
  with x as (select lower(unaccent(p_palavra)) a, lower(unaccent(p_sugestao)) b)
  select _lev(b, a) <= 1
      or (select string_agg(l, '' order by l) from regexp_split_to_table(a, '') l) = (select string_agg(l, '' order by l) from regexp_split_to_table(b, '') l)
      or (_lev(b, a) <= 2 and (select count(*) from produtos p where p.empresa_id = p_empresa and p.ativo and p.deleted_at is null
                                 and lower(unaccent(p.nome)) ~ ('\m' || b)) >= 40)
  from x
$f$;

-- Remédio: dose diferente da pedida, associação no lugar do ativo puro e item que só bateu em palavra genérica ("tabs") saem.
-- Se não sobrar nenhum com a dose, entram os de mesmo ativo e mesma dose em estoque.
create or replace function public._atendente_filtrar_remedio(p_empresa uuid, p_prods jsonb, p_consulta text)
returns jsonb language plpgsql stable set search_path = public, extensions as $f$
declare
  v_q text := lower(unaccent(p_consulta));
  v_doses numeric[];
  v_tok text[];
  v_out jsonb;
  v_ativos text[];
begin
  if p_prods is null or jsonb_typeof(p_prods) <> 'array' or jsonb_array_length(p_prods) = 0 then return p_prods; end if;
  select array_agg(replace(m[1], ',', '.')::numeric) into v_doses from regexp_matches(v_q, '(\d+(?:[.,]\d+)?)\s*mg\M', 'g') m;
  select array_agg(distinct w) into v_tok from regexp_split_to_table(v_q, '[^a-z0-9]+') w
   where length(w) >= 4 and w !~ '^\d'
     and w not in ('para','caes','gato','gatos','cachorro','cachorros','tabs','comprimido','comprimidos','capsula','capsulas','pomada','gotas',
                   'solucao','suspensao','oral','plus','gold','remedio','remedios','caixa','cartela','frasco','filhote','adulto','unidades');
  with it as (
    select t.p, t.o, pr.categoria = 'Farmácia' as farm, lower(unaccent(pr.nome)) nome,
           lower(unaccent(regexp_replace(pr.nome, '\([^)]*\)', ' ', 'g'))) fora,
           (select array_agg(replace(m[1], ',', '.')::numeric) from regexp_matches(lower(pr.nome), '(\d+(?:[.,]\d+)?)\s*mg\M', 'g') m) doses
    from jsonb_array_elements(p_prods) with ordinality t(p, o) join produtos pr on pr.id = (t.p->>'produto_id')::uuid
  ), tok as (select exists (select 1 from it, unnest(v_tok) w where it.nome like '%' || w || '%') algum)
  select coalesce(jsonb_agg(it.p order by it.o), '[]'::jsonb) into v_out from it, tok
  where not it.farm
     or ((v_doses is null or it.doses is null or it.doses && v_doses)
         and (not tok.algum or exists (select 1 from unnest(v_tok) w where it.nome like '%' || w || '%'))
         and (v_doses is null or it.nome !~ '\([^)]*\+' or exists (select 1 from unnest(v_tok) w where it.fora like '%' || w || '%')));
  if jsonb_array_length(v_out) = 0 and v_doses is not null then
    select array_agg(distinct a) into v_ativos from (
      select lower(substring(pr.nome from '\(([^)+]+)\)')) a from produtos pr
       where pr.empresa_id = p_empresa and pr.deleted_at is null and pr.categoria = 'Farmácia'
         and exists (select 1 from unnest(v_tok) w where lower(unaccent(pr.nome)) like '%' || w || '%')) s where a is not null;
    if cardinality(v_ativos) = 1 then
      select coalesce(jsonb_agg(jsonb_build_object('nome', x.nome, 'preco', x.preco, 'preco_promocional', x.preco_promocional,
                                                   'disponivel', true, 'produto_id', x.id) order by x.preco), '[]'::jsonb) into v_out
      from (select pr.* from produtos pr
             where pr.empresa_id = p_empresa and pr.ativo and pr.deleted_at is null and pr.exibir_no_catalogo
               and lower(substring(pr.nome from '\(([^)+]+)\)')) = v_ativos[1]
               and exists (select 1 from regexp_matches(lower(pr.nome), '(\d+(?:[.,]\d+)?)\s*mg\M', 'g') m where replace(m[1], ',', '.')::numeric = any (v_doses))
               and (v_q !~ '\mgat' or lower(unaccent(pr.nome)) ~ '\mgat')
               and (v_q !~ '\m(cao|caes|cachorr)' or lower(unaccent(pr.nome)) ~ '\m(cao|caes)')
               and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = pr.id), 0) > 0
             order by pr.preco limit 6) x;
    end if;
  end if;
  return v_out;
end $f$;
revoke all on function public._atendente_correcao_segura(uuid, text, text) from public, anon, authenticated;
revoke all on function public._atendente_filtrar_remedio(uuid, jsonb, text) from public, anon, authenticated;

do $mig$
declare
  r record; v_def text; v_n int; v_fn text := '';
begin
  for r in select * from (values
    (1, 'whatsapp_atendente_buscar_produto', $a$  v_consulta_cliente text := p_consulta;
begin$a$, $b$  v_consulta_cliente text := p_consulta;
  -- 08/12 (auditoria)
  v_duvida text;
  v_desconhecida text;
  v_porte_medio boolean := false;
begin$b$),
    (2, 'whatsapp_atendente_buscar_produto', $a$        if v_c is not null then
          p_consulta := regexp_replace($a$, $b$        if v_c is not null and not _atendente_correcao_segura(p_empresa_id, v_w, v_c) then
          v_duvida := v_c;  -- 08/12 (Juliana: Puruca virou Purina): parecido demais não é certeza, vira "Seria o X?"
        elsif v_c is not null then
          p_consulta := regexp_replace($b$),
    (3, 'whatsapp_atendente_buscar_produto', $a$  v_r := buscar_produto_v2(p_empresa_id, p_consulta, null,$a$, $b$  -- 08/12 (Stefanie): a foto já diz a espécie ("espécie=cães") e a busca perguntava "é pra cão ou gato?"
  if p_mensagem_id is not null and lower(unaccent(p_consulta)) !~ '\m(cao|caes|cachorr\w*|dog|dogs|gat[oa]s?|felin\w*|canin\w*)\M' then
    declare v_esp text;
    begin
      select string_agg(m[1], ' ') into v_esp from mensagens ms, regexp_matches(lower(unaccent(coalesce(ms.conteudo, ''))), 'especie\s*[=:]\s*([^\n,;]+)', 'g') m
       where ms.id = p_mensagem_id;
      if v_esp ~ '\m(cao|caes|canin\w*|cachorr\w*)\M' and v_esp !~ '(gat|felin)' then p_consulta := p_consulta || ' cão';
      elsif v_esp ~ '(gat|felin)' and v_esp !~ '\m(cao|caes|canin\w*|cachorr\w*)\M' then p_consulta := p_consulta || ' gato'; end if;
    end;
  end if;
  -- 08/12 (Rosilena: Golden raça grande 15kg): marca sem ração de porte grande em estoque, mas com a de porte médio -> mostra a média
  if lower(unaccent(p_consulta)) ~ '\mgrandes?\M' and lower(unaccent(p_consulta)) !~ '(gat|medi|pequen|areia|sache|petisco|tapete|pacote grande|saco grande)' then
    declare v_mr text; v_kg text := substring(lower(p_consulta) from '(\d+)\s*(?:kg|kilos?|quilos?)\M'); v_fil boolean := p_consulta ~* 'filhote';
    begin
      select w into v_mr from regexp_split_to_table(lower(unaccent(p_consulta)), '[^a-z]+') w
       where length(w) >= 5 and w not in ('racao','grande','grandes','porte','adulto','adultos','filhote','filhotes')
         and exists (select 1 from produtos p where p.empresa_id = p_empresa_id and p.ativo and p.deleted_at is null and lower(unaccent(p.nome)) ~ ('^racao ' || w || '\M')) limit 1;
      if v_mr is not null then
        select not bool_or(x.n ~ 'grande') and bool_or(x.n ~ 'medio') into v_porte_medio
        from (select lower(unaccent(p.nome)) n from produtos p
               where p.empresa_id = p_empresa_id and p.ativo and p.deleted_at is null and p.exibir_no_catalogo
                 and lower(unaccent(p.nome)) ~ ('^racao ' || v_mr || '\M.*\mcaes\M')
                 and (lower(p.nome) ~ 'filhote') = v_fil
                 and (v_kg is null or lower(p.nome) ~ ('\m' || v_kg || '\s*kg'))
                 and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = p.id), 0) > 0) x;
        v_porte_medio := coalesce(v_porte_medio, false);
        if v_porte_medio then p_consulta := regexp_replace(p_consulta, '\mgrandes?\M', 'médio', 'gi'); end if;
      end if;
    end;
  end if;
  v_r := buscar_produto_v2(p_empresa_id, p_consulta, null,$b$),
    (4, 'whatsapp_atendente_buscar_produto', $a$    if v_q !~ '\m(cao|caes|cachorr\w*|dog|dogs|canin\w*|gat[oa]s?|gatinh\w*|felin\w*|cat)\M'
       and exists$a$, $b$    -- 08/12 ("omega top 3 500"): nome e dose batem inteiros com um remédio/suplemento -> é esse, não pergunta espécie
    select jsonb_agg(t.p order by t.o) into v_sub
    from jsonb_array_elements(v_prods) with ordinality t(p, o) join produtos pr on pr.id = (t.p->>'produto_id')::uuid
    where pr.categoria = 'Farmácia'
      and (select count(*) >= 3 and bool_and(lower(unaccent(pr.nome)) ~ ('\m' || w)) from regexp_split_to_table(v_q, '[^a-z0-9]+') w where length(w) >= 3);
    if v_sub is not null then v_prods := v_sub; end if;
    if v_q !~ '\m(cao|caes|cachorr\w*|dog|dogs|canin\w*|gat[oa]s?|gatinh\w*|felin\w*|cat)\M'
       and exists$b$),
    (5, 'whatsapp_atendente_buscar_produto', $a$    v_r := jsonb_set(coalesce(v_r, '{}'::jsonb), '{produtos}', v_prods);$a$,
     $b$    -- 08/12 (Camila: Maxicam 4mg mostrou 2mg; Lactobac trouxe antibiótico)
    v_prods := coalesce(_atendente_filtrar_remedio(p_empresa_id, v_prods, p_consulta), '[]'::jsonb);
    v_r := jsonb_set(coalesce(v_r, '{}'::jsonb), '{produtos}', v_prods);$b$),
    (6, 'whatsapp_atendente_buscar_produto', $a$        where not r.granel and r.por_kg is not null order by r.por_kg, r.peso desc limit 1));
  end if;$a$, $b$        where not r.granel and r.por_kg is not null order by r.por_kg, r.peso desc limit 1));
    -- 08/12 (Marilene: 2,5kg a 34,76/kg oferecido como vantagem sobre o de 1kg a 33,90)
    if (v_out->'recomendar_pacote'->>'preco_por_kg')::numeric >= (v_out->'recomendar_pacote'->'menor_pacote'->>'preco_por_kg')::numeric then
      v_out := (v_out - 'recomendar_pacote') || jsonb_build_object('instrucao_pacote',
        'O pacote maior NÃO sai mais barato por quilo: não recomende o maior, não fale em preço do quilo e não diga que rende mais.');
    end if;
  end if;$b$),
    (7, 'whatsapp_atendente_buscar_produto', $a$'comprimidos','capsula','capsulas','liquido','gotas','suspensao','solucao')$a$,
     $b$'comprimidos','capsula','capsulas','liquido','gotas','suspensao','solucao',
                       'cartela','cartelas','blister','caixinha','bisnaga','bisnagas','especial','racas','medias','grandes','pequenas')$b$),
    (8, 'whatsapp_atendente_buscar_produto', $a$  if v_bloq is not null or v_fraca then
    v_lista := null;$a$, $b$  -- 08/12: nome que não existe no catálogo -> diz que não tem, em vez de perguntar espécie/peso (Clavaseptin, Zenrelia, gaiola)
  if v_fraca and v_corrigido is null then
    select w into v_desconhecida from regexp_split_to_table(lower(unaccent(v_consulta_cliente)), '[^a-z]+') with ordinality s(w, i)
     where length(w) >= 5
       and w not in ('quero','queria','gostaria','preciso','precisava','tarde','noite','obrigado','obrigada','remedio','remedios','alguma','algum',
                     'outro','outra','pacote','tamanho','sabor','melhor','barato','barata','desconto','promocao','oferta','dentes','sensiveis','sensivel',
                     'macio','macios','idoso','idosa','velhinho','comprimido','comprimidos','capsula','capsulas','liquido','gotas','suspensao','solucao',
                     'cartela','cartelas','blister','caixinha','bisnaga','bisnagas','especial','racas','medias','grandes','pequenas','cachorrinho',
                     'cachorrinha','gatinho','gatinha','vomito','diarreia','coceira','alergia','febre','quilos','kilos')
       and not exists (select 1 from produtos p where p.empresa_id = p_empresa_id and p.ativo and p.deleted_at is null and lower(unaccent(p.nome)) like '%' || w || '%')
     order by i limit 1;
    if v_desconhecida is not null then v_bloq := null; end if;
  end if;
  if v_bloq is not null or v_fraca then
    v_lista := null;$b$),
    (9, 'whatsapp_atendente_buscar_produto', $a$        when v_fraca then 'A busca$a$, $b$        when v_desconhecida is not null then 'A loja NÃO TEM nenhum produto com o nome "' || v_desconhecida || '". Diga isso já, na primeira frase ("' || initcap(v_desconhecida) || ' não tenho no momento 🥺"). NÃO pergunte espécie, peso, modelo nem detalhes, NÃO diga "vou conferir" e não use a [LISTA] desta busca. '
          || case when v_duvida is not null then 'Pode ser erro de escrita: complete com "Seria ' || v_duvida || '?" só se for o mesmo tipo de produto. ' else '' end
          || 'Se for ração, areia, petisco, sachê ou tapete: busque de novo SÓ o tipo + o que ele já disse (sem esse nome) e mostre com "mas tenho essas: [LISTA]". Se for remédio ou suplemento: não ofereça outro no lugar. Se "' || v_desconhecida || '" for só característica (raça do pet, cor, sintoma), e não nome de produto, busque de novo sem essa palavra.'
        when v_fraca then 'A busca$b$),
    (10, 'whatsapp_atendente_buscar_produto', $a$  v_out := v_out || jsonb_build_object('lista_numerada', v_lista,$a$, $b$  if v_porte_medio and v_lista is not null then
    v_out := v_out || jsonb_build_object('instrucao_porte', 'Dessa marca não temos a de porte grande: estas são de PORTE MÉDIO. Diga isso com clareza ("da porte grande não tenho, tenho a de porte médio") e mostre a [LISTA].');
  end if;
  v_out := v_out || jsonb_build_object('lista_numerada', v_lista,$b$),

    (20, 'whatsapp_atendente_preparar', $a$    and coalesce(metadata->>'origem','') <> 'historico';
  select mensagem_id_externa into v_wamid$a$, $b$    and coalesce(metadata->>'origem','') <> 'historico'
    -- 08/12: aviso do sistema, "apagou mensagem" e a mensagem apagada não entram; a editada vale só na versão nova
    and tipo not in ('revoke', 'system')
    and not exists (select 1 from mensagens ap where ap.conversa_id = v_cv.id and ap.tipo in ('revoke', 'edit')
                      and coalesce(ap.metadata->'whatsapp'->'revoke'->>'original_message_id', ap.metadata->'whatsapp'->'edit'->>'original_message_id') = mensagens.mensagem_id_externa);
  select mensagem_id_externa into v_wamid$b$),
    (21, 'whatsapp_atendente_preparar', $a$    'ultima_lista', v_cv.contexto->'ultima_lista'->'itens',$a$, $b$    'ultima_lista', v_cv.contexto->'ultima_lista'->'itens',
    -- 08/12 (Rodrigo: vermífugo virou areia): lista de outro atendimento, ou anterior à última busca sem resultado, não serve de base
    'ultima_lista_atual', coalesce((select ml.created_at >= coalesce(v_inicio, '-infinity')
                                       and not exists (select 1 from mensagens mb where mb.id::text = v_cv.contexto->>'lista_bloqueada' and mb.created_at > ml.created_at)
                                      from mensagens ml where ml.id::text = v_cv.contexto->'ultima_lista'->>'mensagem_id'), false),$b$),

    (30, '_whatsapp_atendente_guarda', $a$    and created_at > now() - interval '1 day' and coalesce(metadata->>'origem','') <> 'historico';$a$,
     $b$    and created_at > now() - interval '1 day' and coalesce(metadata->>'origem','') <> 'historico'
    and not exists (select 1 from mensagens ap where ap.conversa_id = p_conversa and ap.tipo = 'revoke'
                      and ap.metadata->'whatsapp'->'revoke'->>'original_message_id' = mensagens.mensagem_id_externa)
    -- correção de digitação numa mensagem já respondida não pede resposta nova; se mudou número ou o sentido, pede
    and not (tipo = 'edit' and exists (select 1 from mensagens og where og.conversa_id = p_conversa
                      and og.mensagem_id_externa = mensagens.metadata->'whatsapp'->'edit'->>'original_message_id'
                      and og.created_at <= coalesce(p_desde, '-infinity')
                      and regexp_replace(coalesce(og.conteudo,''), '\D', '', 'g') = regexp_replace(coalesce(mensagens.conteudo,''), '\D', '', 'g')
                      and similarity(coalesce(og.conteudo,''), coalesce(mensagens.conteudo,'')) >= 0.5));$b$),
    (31, '_whatsapp_atendente_guarda', $a$  if v_tipos is null then return null; end if;
  if v_tipos <@ array['reaction','sticker'] then return 'so_reacao'; end if;$a$,
     $b$  if v_tipos is null then
    -- 08/12: só sobrou mensagem apagada ou correção de digitação
    if exists (select 1 from mensagens where conversa_id = p_conversa and direcao = 'incoming' and tipo in ('revoke','edit')
                 and created_at > coalesce(p_desde, '-infinity')) then return 'apagada_ou_editada'; end if;
    return null;
  end if;
  if v_tipos <@ array['reaction','sticker','revoke','system'] then return 'so_reacao'; end if;$b$),
    (32, '_whatsapp_atendente_guarda', $a$r.conteudo ilike 'Não consegui entender%'$a$, $b$r.conteudo ~* '^(N[aã]o consegui (entender|identificar|abrir)|Recebi, obrigada)'$b$),

    (40, 'whatsapp_retorno_candidatos', $a$    and coalesce(cv.estado, '') <> 'atendente'$a$, $b$    -- 08/12 (Leca, Rubi, Fabi): quem deve resposta é a loja, ou o cliente já disse que volta / se despediu
    and coalesce(ult.conteudo, '') !~* '(vou (conferir|verificar|confirmar|ver )|j[aá] te (falo|confirmo|aviso|retorno)|s[oó] um instante)'
    and not (coalesce((cv.contexto->>'chamou_dono_em')::timestamptz, '-infinity') > now() - interval '20 hours'
             and cv.contexto->>'chamou_dono_motivo' = 'precisa_humano'
             and not exists (select 1 from mensagens lj where lj.conversa_id = cv.id and lj.metadata->>'origem' = 'loja_celular'
                               and lj.created_at > (cv.contexto->>'chamou_dono_em')::timestamptz))
    and not exists (select 1 from (select i.conteudo from mensagens i where i.conversa_id = cv.id and i.direcao = 'incoming'
                                    and i.created_at > now() - interval '20 hours' order by i.created_at desc limit 3) u
                    where u.conteudo ~* '(te (respondo|retorno|aviso|chamo|falo)|j[aá] (te )?retorno|vou (pensar|perguntar|mostrar|falar com|pedir amanh)|amanh[aã]|mais tarde|pr[oó]xima|agrade[cç]o|obrigad|\mobg|n[aã]o tenho .*dinheiro|n[aã]o quero|vou querer n[aã]o|deixa pra|desist)')
    and coalesce(cv.estado, '') <> 'atendente'$b$),

    (50, 'whatsapp_atendente_frete', $a$  if p_distancia is null or p_distancia < 0 then$a$, $b$  -- 08/12 (Aline): o Google Maps falhou (403) e ela dizia que o endereço não existia. -2 = falha do mapa, não do endereço.
  if p_distancia = -2 then
    if p_mensagem_id is not null then
      perform whatsapp_atendente_chamar_dono(p_mensagem_id, 'precisa_humano',
        'O mapa do Google falhou e não calculei a entrega. Confira o endereço na conversa e passe o valor pro cliente.',
        null, null, null, null, null, null, null, null, null);
    end if;
    return jsonb_build_object('atende', null, 'motivo', 'mapa_fora_do_ar', 'instrucao',
      'O cálculo da entrega falhou por nossa conta; o endereço do cliente está CERTO. NÃO diga que não localizou, NÃO peça CEP nem referência e não invente valor. Responda "Já te confirmo o valor certinho da entrega ☺️" e siga com o próximo passo do pedido. A loja já foi avisada.');
  end if;
  if p_distancia is null or p_distancia < 0 then$b$),
    (51, 'whatsapp_atendente_frete', $a$    return jsonb_build_object('atende', false, 'motivo', 'fora_da_area_de_entrega');$a$,
     $b$    -- 08/12 (Vivi, Tijuca): sem o texto do frete, a trava trocava "não entregamos" por "me passa a rua" pra quem já tinha passado
    if p_mensagem_id is not null then
      update conversas cv set contexto = coalesce(cv.contexto, '{}'::jsonb)
        || jsonb_build_object('ultimo_frete', jsonb_build_object('mensagem_id', p_mensagem_id, 'texto', 'Ainda não estamos atendendo essa região 🥺'))
      from mensagens m where m.id = p_mensagem_id and cv.id = m.conversa_id;
    end if;
    return jsonb_build_object('atende', false, 'motivo', 'fora_da_area_de_entrega',
      'instrucao', 'Diga com carinho que ainda não atendemos essa região (use [FRETE]) e agradeça. Não peça a rua de novo, não ofereça produto, exceção nem aviso futuro.');$b$),

    (60, 'whatsapp_texto_mensagem', $a$    m->'text'->>'body',$a$, $b$    m->'text'->>'body',
    m->'edit'->'message'->'text'->>'body',$b$)
  ) as e(ord, fn, de, para) order by ord
  loop
    if r.fn <> v_fn then
      insert into _backup_funcoes (nome, def, em)
      select r.fn || '_08_12_antes', pg_get_functiondef(p.oid), now() from pg_proc p where p.proname = r.fn and p.pronamespace = 'public'::regnamespace;
      v_fn := r.fn;
    end if;
    select count(*) into v_n from pg_proc p where p.proname = r.fn and p.pronamespace = 'public'::regnamespace;
    if v_n <> 1 then raise exception 'função % tem % versões', r.fn, v_n; end if;
    select replace(pg_get_functiondef(p.oid), E'\r', '') into v_def from pg_proc p where p.proname = r.fn and p.pronamespace = 'public'::regnamespace;
    v_n := (length(v_def) - length(replace(v_def, r.de, ''))) / length(r.de);
    if v_n <> 1 then raise exception 'troca % em %: trecho aparece % vezes', r.ord, r.fn, v_n; end if;
    execute replace(v_def, r.de, r.para);
  end loop;
end $mig$;
