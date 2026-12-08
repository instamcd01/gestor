-- Conversa com o chefe de gabinete dentro do Gestor (Lucas aprovou em 08/12/2026).
-- O dono escreve no app (chefe_responder); o PC busca a cada 5 min, responde e atualiza as pendências do Cérebro.
-- Só o dono escreve, porque o texto vira mudança nas pendências; gerente lê, como no resumo.

create table if not exists public.chefe_mensagens (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.empresas(id) on delete cascade,
  de text not null check (de in ('dono', 'chefe')),
  texto text not null,
  usuario_id uuid,
  processada_em timestamptz,
  criado_em timestamptz not null default now()
);
create index if not exists chefe_mensagens_empresa_idx on public.chefe_mensagens (empresa_id, criado_em desc);
alter table public.chefe_mensagens enable row level security;
revoke all on public.chefe_mensagens from public, anon, authenticated;
grant select on public.chefe_mensagens to authenticated;
drop policy if exists chefe_mensagens_le on public.chefe_mensagens;
create policy chefe_mensagens_le on public.chefe_mensagens for select to authenticated
  using (empresa_id = (select public.get_empresa_id()) and (select public.get_papel()) in ('dono', 'gerente'));

-- app → banco
create or replace function public.chefe_responder(p_texto text)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_emp uuid := public.get_empresa_id();
  v_texto text := trim(coalesce(p_texto, ''));
  v_id uuid;
begin
  if v_emp is null or public.get_papel() is distinct from 'dono'
     or not exists (select 1 from public.chefe_acesso a where a.empresa_id = v_emp and a.ativo) then
    raise exception 'Só o dono da loja fala com o chefe de gabinete.' using errcode = '42501';
  end if;
  if v_texto = '' or length(v_texto) > 2000 then
    raise exception 'A mensagem precisa ter entre 1 e 2000 letras.' using errcode = '22023';
  end if;
  if (select count(*) from public.chefe_mensagens m where m.empresa_id = v_emp and m.de = 'dono' and m.processada_em is null) >= 20 then
    raise exception 'Já há 20 mensagens esperando o chefe. Ligue o PC pra ele responder.' using errcode = '54000';
  end if;
  insert into public.chefe_mensagens (empresa_id, de, texto, usuario_id) values (v_emp, 'dono', v_texto, auth.uid()) returning id into v_id;
  return v_id;
end;
$function$;
revoke all on function public.chefe_responder(text) from public, anon;
grant execute on function public.chefe_responder(text) to authenticated;

-- PC ← banco
create or replace function public.chefe_pendentes(p_chave text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v_emp uuid;
begin
  select a.empresa_id into v_emp from public.chefe_acesso a
  where a.ativo and a.chave_hash = encode(extensions.digest(coalesce(p_chave, ''), 'sha256'), 'hex');
  if v_emp is null then raise exception 'acesso negado' using errcode = '42501'; end if;
  return jsonb_build_object(
    'novas', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'texto', m.texto, 'em', to_char(m.criado_em at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI')) order by m.criado_em), '[]')
              from public.chefe_mensagens m where m.empresa_id = v_emp and m.de = 'dono' and m.processada_em is null),
    'anteriores', (select coalesce(jsonb_agg(jsonb_build_object('de', t.de, 'texto', t.texto, 'em', to_char(t.criado_em at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI')) order by t.criado_em), '[]')
                   from (select m.* from public.chefe_mensagens m where m.empresa_id = v_emp and (m.de = 'chefe' or m.processada_em is not null)
                         order by m.criado_em desc limit 12) t));
end;
$function$;
revoke all on function public.chefe_pendentes(text) from public, authenticated;
grant execute on function public.chefe_pendentes(text) to anon;

-- PC → banco: resposta na conversa + push. Repetir a chamada com as mesmas mensagens não duplica.
-- Sem ids = aviso avulso (a sessão do Claude contando o resultado de uma ordem).
create or replace function public.chefe_enviar_resposta(p_chave text, p_ids uuid[], p_texto text)
returns text
language plpgsql
security definer
set search_path to ''
as $function$
declare v_emp uuid; v_n int; v_id uuid := gen_random_uuid();
begin
  select a.empresa_id into v_emp from public.chefe_acesso a
  where a.ativo and a.chave_hash = encode(extensions.digest(coalesce(p_chave, ''), 'sha256'), 'hex')
  for update;
  if v_emp is null then raise exception 'acesso negado' using errcode = '42501'; end if;
  if coalesce(trim(p_texto), '') = '' then raise exception 'falta o texto' using errcode = '22023'; end if;
  update public.chefe_mensagens set processada_em = now()
  where empresa_id = v_emp and de = 'dono' and processada_em is null and id = any(p_ids);
  get diagnostics v_n = row_count;
  if v_n = 0 and cardinality(coalesce(p_ids, '{}')) > 0 then return 'ja_respondida'; end if;
  insert into public.chefe_mensagens (empresa_id, de, texto) values (v_emp, 'chefe', left(trim(p_texto), 3000));
  insert into public.notificacoes (id, entidade_tipo, entidade_id, empresa_id, tipo, titulo, mensagem)
  values (v_id, 'notificacao', v_id, v_emp, 'chefe_resposta', 'Chefe de gabinete respondeu', left(trim(p_texto), 1500));
  return 'ok';
end;
$function$;
revoke all on function public.chefe_enviar_resposta(text, uuid[], text) from public, authenticated;
grant execute on function public.chefe_enviar_resposta(text, uuid[], text) to anon;

-- resumo diário também entra na conversa; 'chefe_resposta' com a mesma trava de 'chefe_resumo'
do $do$
declare d text; n text; p record;
begin
  select pg_get_functiondef('public.chefe_avisar(text,text,text)'::regprocedure) into d;
  if d not like '%chefe_mensagens%' then
    n := replace(d, '  return ''ok'';', E'  insert into public.chefe_mensagens (empresa_id, de, texto) values (v_emp, ''chefe'', left(p_mensagem, 3000));\n  return ''ok'';');
    if n = d then raise exception 'chefe_avisar não trocou'; end if;
    execute n;
  end if;
  select pg_get_functiondef('public.notificar_push_notificacao()'::regprocedure) into d;
  if d not like '%''chefe_resposta''%' then
    n := replace(d, '''chefe_resumo'']', '''chefe_resumo'', ''chefe_resposta'']');
    if n = d then raise exception 'push não trocou'; end if;
    execute n;
  end if;
  for p in select policyname, qual from pg_policies where schemaname = 'public' and tablename = 'notificacoes' and qual like '%chefe_resumo%' and qual not like '%chefe_resposta%' loop
    execute format('alter policy %I on public.notificacoes using (%s)', p.policyname, replace(p.qual, '''chefe_resumo''::text', '''chefe_resumo''::text, ''chefe_resposta''::text'));
  end loop;
  if (select count(*) from pg_policies where schemaname = 'public' and tablename = 'notificacoes' and qual like '%chefe_resposta%') <> 3 then
    raise exception 'políticas não trocaram';
  end if;
end $do$;

-- resumos que já saíram
insert into public.chefe_mensagens (empresa_id, de, texto, criado_em)
select n.empresa_id, 'chefe', n.mensagem, n.created_at from public.notificacoes n
where n.tipo = 'chefe_resumo' and not exists (select 1 from public.chefe_mensagens m where m.empresa_id = n.empresa_id and m.de = 'chefe');
