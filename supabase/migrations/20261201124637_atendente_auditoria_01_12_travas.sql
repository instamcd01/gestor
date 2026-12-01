-- 1) Fornecedores, vendedores e robôs de outras empresas: atendente não responde.
update whatsapp_plantao set nao_atender = (
  select array_agg(distinct x) from unnest(nao_atender || array[
    '5521974794808', -- Europet (distribuidora)
    '5562982813690', -- Gancho (marketing)
    '5554981620320', -- Josiane (Intersul)
    '555433233186',  -- Gabriel (vendedor)
    '551140002113',  -- robô Pet2Pet
    '551321911090'   -- robô Shopee
  ]) x)
where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4';

-- 2) Follow-up "Conseguiu ver?": nunca por causa de mensagem de rota (motoboy), nunca pra entregador,
--    e só 1 vez por mensagem do cliente (antes repetia todo dia às 08:00).
create or replace function public.whatsapp_retorno_candidatos()
 returns table(empresa_id uuid, conversa_id uuid, wa_id text, phone_number_id text, access_token text, texto text)
 language sql stable security definer set search_path to 'public'
as $function$
  with ult as (
    select distinct on (m.conversa_id) m.conversa_id, m.id, m.direcao, m.metadata, m.created_at, m.conteudo
    from mensagens m
    where m.created_at > now() - interval '20 hours'
    order by m.conversa_id, m.created_at desc
  )
  select cv.empresa_id, cv.id, regexp_replace(cv.telefone, '\D', '', 'g'), ew.phone_number_id, nullif(ew.access_token, ''),
         case when cl.nome is null or split_part(trim(cl.nome), ' ', 1) ~* '^(cliente|\+?\d)'
              then 'Oi! Conseguiu ver? Se quiser, já deixo separado pra entrega hoje ☺️'
              else 'Oi, ' || initcap(split_part(trim(cl.nome), ' ', 1)) || '! Conseguiu ver? Se quiser, já deixo separado pra entrega hoje ☺️' end
  from ult
  join conversas cv on cv.id = ult.conversa_id
  join whatsapp_plantao p on p.empresa_id = cv.empresa_id
  join empresa_whatsapp ew on ew.empresa_id = cv.empresa_id and ew.status <> 'desconectado'
  left join clientes cl on cl.id = cv.cliente_id
  where p.retorno_ativo and p.modo <> 'desligado'
    and ult.direcao = 'outgoing' and ult.metadata->>'atendente' = 'true'
    and coalesce(ult.conteudo, '') !~ '(^(Rota é sua|Poxa, essa rota|Essa rota já|A rota já)|kitsune\.)'
    and ult.created_at < now() - make_interval(mins => p.retorno_apos_min)
    and exists (select 1 from mensagens a where a.conversa_id = cv.id and a.direcao = 'outgoing' and a.metadata->>'atendente' = 'true'
                  and a.created_at > ult.created_at - interval '5 minutes' and a.conteudo ~ 'R\$\s?\d'
                  and a.conteudo !~ '(^(Rota é sua|Poxa, essa rota|Essa rota já|A rota já)|kitsune\.)')
    and exists (select 1 from mensagens i where i.conversa_id = cv.id and i.direcao = 'incoming' and i.created_at > now() - interval '20 hours')
    and coalesce(cv.estado, '') <> 'atendente'
    and coalesce((cv.contexto->>'robo_pausado_ate')::timestamptz, '-infinity') < now()
    and public._whatsapp_nao_atender(cv.empresa_id, cv.telefone) is null
    and not exists (select 1 from entregadores e where e.empresa_id = cv.empresa_id and e.deleted_at is null
                      and right(regexp_replace(coalesce(e.telefone,''), '\D', '', 'g'), 10) = right(regexp_replace(cv.telefone, '\D', '', 'g'), 10))
    and regexp_replace(cv.telefone, '\D', '', 'g') not like '55219000000%'
    and not exists (select 1 from mensagens r where r.conversa_id = cv.id and r.metadata->>'retorno' = 'true'
                      and r.created_at > coalesce((select max(i.created_at) from mensagens i where i.conversa_id = cv.id and i.direcao = 'incoming'), '-infinity'))
    and not exists (select 1 from pedidos pd where pd.cliente_id = cv.cliente_id and pd.created_at > ult.created_at - interval '10 minutes')
    and not exists (select 1 from mensagens s where s.conversa_id = cv.id and s.conteudo like '🧾 *Seu pedido*%' and s.created_at > now() - interval '20 hours')
    and public._loja_aberta_agora(cv.empresa_id, 60)
$function$;

-- 3) Guardas antes da IA responder (sem gastar OpenAI):
--    reação/figurinha sozinha; mídia não suportada repetida; "obrigado" depois de despedida;
--    robô de outra empresa (menu/“resposta inválida”) pausa 24 h; mesma resposta 3x seguidas = loop.
create or replace function public._whatsapp_atendente_guarda(p_conversa uuid, p_desde timestamptz)
 returns text language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_tipos text[]; v_txt text; v_ult_saida text; v_rep int;
begin
  select array_agg(distinct coalesce(tipo,'text')), string_agg(coalesce(conteudo,''), ' ')
    into v_tipos, v_txt
  from mensagens
  where conversa_id = p_conversa and direcao = 'incoming' and created_at > coalesce(p_desde, '-infinity')
    and created_at > now() - interval '1 day' and coalesce(metadata->>'origem','') <> 'historico';

  if v_tipos is null then return null; end if;
  if v_tipos <@ array['reaction','sticker'] then return 'so_reacao'; end if;

  if v_txt ~* '(resposta inv[aá]lida|selecione um dos itens|operador\(a\) humano|chat encerrado|seja bem-vindo\(a\) [àa]|whatsapp oficial d|baixe agora nosso aplicativo|digite o n[uú]mero da op)' then
    update conversas set contexto = coalesce(contexto,'{}'::jsonb) || jsonb_build_object('robo_pausado_ate', now() + interval '24 hours', 'robo_pausado_motivo', 'robo_de_outra_empresa')
     where id = p_conversa;
    return 'robo_de_outra_empresa';
  end if;

  select conteudo into v_ult_saida from mensagens
   where conversa_id = p_conversa and direcao = 'outgoing' order by created_at desc limit 1;

  if (v_tipos <@ array['unsupported','interactive','reaction','sticker'] or btrim(v_txt) ~ '^(\[(unsupported|interactive)\]\s*)+$')
     and exists (select 1 from mensagens r where r.conversa_id = p_conversa and r.metadata->>'origem' = 'robo'
                   and r.conteudo ilike 'Não consegui entender%' and r.created_at > now() - interval '6 hours') then
    return 'midia_nao_suportada_repetida';
  end if;

  if btrim(v_txt) ~* '^[\s!.,❤️🙏😊🥰👍🏻🏼🏽😍🤗💕]*(obg|obgd|obgda|obrigad[oa]|muito obrigad[oa]|valeu|vlw|grat[ao]|gratid[aã]o|ok|okay|blz|beleza|show|perfeito|t[aá] bom|t[aá] legal|certo|combinado|tudo certo)?[\s!.,❤️🙏😊🥰👍🏻🏼🏽😍🤗💕]*$'
     and coalesce(v_ult_saida,'') ~* '(agrade[cç]|imagina|por nada|disponha|conte sempre|[oó]tim[oa] (dia|tarde|noite|semana|domingo|s[aá]bado)|obrigad)' then
    return 'agradecimento_apos_despedida';
  end if;

  select count(*) into v_rep from (
    select left(conteudo, 30) c from mensagens
     where conversa_id = p_conversa and metadata->>'origem' = 'robo' and created_at > now() - interval '30 minutes'
     order by created_at desc limit 3) x
  group by c order by count(*) desc limit 1;
  if coalesce(v_rep,0) >= 3 then
    update conversas set contexto = coalesce(contexto,'{}'::jsonb) || jsonb_build_object('robo_pausado_ate', now() + interval '2 hours', 'robo_pausado_motivo', 'loop_resposta_repetida')
     where id = p_conversa;
    return 'loop_resposta_repetida';
  end if;
  return null;
end $function$;
revoke all on function public._whatsapp_atendente_guarda(uuid, timestamptz) from public, anon, authenticated;
