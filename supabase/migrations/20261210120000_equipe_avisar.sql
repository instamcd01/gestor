-- Avisos da equipe (cardápio do @lukz e robô da Hype) pela notificação do Gestor, no lugar do
-- modelo hype_aviso_equipe do WhatsApp, que a Meta segura como marketing (Lucas, 10/12/2026).
-- Tipo novo 'aviso_equipe': só dono e gerente recebem e leem (o texto pode ter telefone de cliente da Hype).
-- Chave própria (EQUIPE_AVISO_CHAVE no motor da Hype): não dá acesso a chefe_dados_loja.

create or replace function public.equipe_avisar(p_chave text, p_titulo text, p_mensagem text)
returns text
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_emp uuid;
  v_id uuid := gen_random_uuid();
begin
  if encode(extensions.digest(coalesce(p_chave, ''), 'sha256'), 'hex') <> '4dc7823162023a0fcab165e37ffc4ded951dacb34a9f940ea3a53453dcc72c3c' then
    raise exception 'acesso negado' using errcode = '42501';
  end if;
  if coalesce(trim(p_mensagem), '') = '' then
    raise exception 'falta a mensagem' using errcode = '22023';
  end if;
  -- a loja do Lucas = a que tem o chefe de gabinete ligado
  select a.empresa_id into v_emp from public.chefe_acesso a where a.ativo order by a.empresa_id limit 1 for update;
  if v_emp is null then
    raise exception 'sem loja' using errcode = '42501';
  end if;
  -- freio contra robô em loop
  if (select count(*) from public.notificacoes n where n.empresa_id = v_emp and n.tipo = 'aviso_equipe'
      and n.created_at > now() - interval '1 hour') >= 40 then
    return 'limite_por_hora';
  end if;
  insert into public.notificacoes (id, entidade_tipo, entidade_id, empresa_id, tipo, titulo, mensagem)
  values (v_id, 'notificacao', v_id, v_emp, 'aviso_equipe',
          left(coalesce(nullif(trim(p_titulo), ''), 'Aviso da equipe'), 120), left(trim(p_mensagem), 1500));
  return 'ok';
end;
$function$;
revoke all on function public.equipe_avisar(text, text, text) from public, authenticated;
grant execute on function public.equipe_avisar(text, text, text) to anon;

-- push e leitura só pra dono/gerente: soma o tipo nas listas que já existem
do $do$
declare d text; n text; p record;
begin
  select pg_get_functiondef('public.notificar_push_notificacao()'::regprocedure) into d;
  if d not like '%''aviso_equipe''%' then
    n := replace(d, '''chefe_resposta'']', '''chefe_resposta'', ''aviso_equipe'']');
    if n = d then raise exception 'push não trocou'; end if;
    execute n;
  end if;
  for p in select policyname, qual from pg_policies where schemaname = 'public' and tablename = 'notificacoes' and qual like '%chefe_resposta%' and qual not like '%aviso_equipe%' loop
    execute format('alter policy %I on public.notificacoes using (%s)', p.policyname, replace(p.qual, '''chefe_resposta''::text', '''chefe_resposta''::text, ''aviso_equipe''::text'));
  end loop;
  if (select count(*) from pg_policies where schemaname = 'public' and tablename = 'notificacoes' and qual like '%aviso_equipe%') <> 3 then
    raise exception 'políticas não trocaram';
  end if;
end $do$;
