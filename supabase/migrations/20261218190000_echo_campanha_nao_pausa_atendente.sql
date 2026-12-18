-- 18/12 (Lucas): mensagem de campanha mandada pelo celular da loja não é "a loja assumiu a
-- conversa" — não pausa a atendente por 12 h. Conta como campanha quando o cliente está numa
-- campanha ativa e o texto enviado contém a frase mais longa do texto padrão dela (linha sem
-- {campo}, com 25+ letras). Texto editado na mão ou conversa normal continuam pausando.
-- A mensagem fica marcada com metadata.campanha = true.
create or replace function public._whatsapp_echo_campanha(p_mensagem_id uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1
    from mensagens m
    join conversas cv on cv.id = m.conversa_id
    join campanha_contatos cc on cc.empresa_id = cv.empresa_id
     and right(regexp_replace(cc.telefone, '\D', '', 'g'), 9) = right(regexp_replace(coalesce(cv.telefone, ''), '\D', '', 'g'), 9)
    join campanhas_ativacao ca on ca.id = cc.campanha_id and ca.deleted_at is null
    cross join lateral (
      select trim(l) as frase
      from regexp_split_to_table(coalesce(ca.mensagem_padrao, ''), '\n') l
      where length(trim(l)) >= 25 and position('{' in l) = 0
      order by length(trim(l)) desc limit 1
    ) f
    where m.id = p_mensagem_id
      and length(regexp_replace(coalesce(cv.telefone, ''), '\D', '', 'g')) >= 10
      and position(regexp_replace(f.frase, '\s+', ' ', 'g') in regexp_replace(coalesce(m.conteudo, ''), '\s+', ' ', 'g')) > 0
  );
$function$;

do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_receber_webhook'::regproc);
  if position('_whatsapp_echo_campanha' in d) > 0 then return; end if;
  n := replace(d,
$o$              update public.conversas cv
              set contexto = coalesce(cv.contexto, '{}'::jsonb) || jsonb_build_object('robo_pausado_ate', now() + interval '12 hours')
              from public.mensagens m where m.id = v_novo and cv.id = m.conversa_id
                and not public._whatsapp_texto_automatico_app(v_empresa, m.conteudo);$o$,
$n$              -- 18/12: mensagem de campanha mandada pelo celular também não pausa
              if public._whatsapp_echo_campanha(v_novo) then
                update public.mensagens set metadata = coalesce(metadata, '{}'::jsonb) || '{"campanha": true}'::jsonb
                where id = v_novo;
              else
              update public.conversas cv
              set contexto = coalesce(cv.contexto, '{}'::jsonb) || jsonb_build_object('robo_pausado_ate', now() + interval '12 hours')
              from public.mensagens m where m.id = v_novo and cv.id = m.conversa_id
                and not public._whatsapp_texto_automatico_app(v_empresa, m.conteudo);
              end if;$n$);
  if n = d then raise exception 'trecho não encontrado em whatsapp_receber_webhook'; end if;
  execute n;
end $$;

-- Conversas pausadas hoje só por mensagem de campanha (sem outra mensagem da loja depois): despausa.
update conversas cv
   set contexto = cv.contexto - 'robo_pausado_ate'
 where (cv.contexto->>'robo_pausado_ate')::timestamptz > now()
   and exists (select 1 from mensagens m where m.conversa_id = cv.id and m.direcao = 'outgoing'
                and m.metadata->>'origem' = 'loja_celular' and m.created_at > now() - interval '12 hours'
                and public._whatsapp_echo_campanha(m.id))
   and not exists (select 1 from mensagens m where m.conversa_id = cv.id and m.direcao = 'outgoing'
                    and m.metadata->>'origem' = 'loja_celular' and m.created_at > now() - interval '12 hours'
                    and not public._whatsapp_echo_campanha(m.id));
