-- Redes sociais (pedido do Lucas 08/12): painel no Gestor pra planejar, aprovar e
-- publicar sozinho no Instagram, com constância diária.
--
-- * posts_conteudo (existia vazia desde 25/08) vira a agenda: UMA linha por canal
--   (stories, feed, status), as do mesmo post dividem o grupo_id.
-- * stories/feed: a Edge Function `social-publicar` publica na hora (só 'aprovado').
-- * status do WhatsApp não tem API oficial: na hora marcada vira notificação e o
--   dono compartilha pelo Gestor ('avisado' → 'publicado').
-- * social_instagram_posts: o que saiu no perfil por qualquer caminho (Gestor, app do
--   Instagram, motor da Hype) — é daí que sai a constância.

-- 1. Agenda ------------------------------------------------------------------
alter table public.posts_conteudo
  add column if not exists grupo_id uuid not null default gen_random_uuid(),
  add column if not exists titulo text,
  add column if not exists agendado_para timestamptz,
  add column if not exists midia_tipo text not null default 'imagem',
  add column if not exists meta_container_id text,
  add column if not exists reservado_em timestamptz,
  add column if not exists erro text,
  add column if not exists aprovado_em timestamptz;

alter table public.posts_conteudo drop constraint if exists posts_conteudo_midia_tipo_check;
alter table public.posts_conteudo add constraint posts_conteudo_midia_tipo_check check (midia_tipo in ('imagem', 'video'));

alter table public.posts_conteudo drop constraint posts_conteudo_status_check;
alter table public.posts_conteudo add constraint posts_conteudo_status_check check (status in
  ('planejado', 'pendente_aprovacao', 'aprovado', 'publicando', 'avisado', 'recusado', 'publicado', 'cancelado', 'erro'));

create unique index if not exists posts_conteudo_grupo_canal_uk on public.posts_conteudo (grupo_id, canal);
create index if not exists posts_conteudo_empresa_agenda_idx on public.posts_conteudo (empresa_id, agendado_para);
create index if not exists posts_conteudo_vencidos_idx on public.posts_conteudo (agendado_para) where status in ('aprovado', 'publicando');

-- Publica no perfil da loja: só dono/gerente mexe (antes: qualquer papel).
drop policy if exists posts_conteudo_isolamento on public.posts_conteudo;
create policy posts_conteudo_isolamento on public.posts_conteudo for all to authenticated
  using (empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente'))
  with check (empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente'));

-- 2. Configuração por loja ---------------------------------------------------
create table if not exists public.social_config (
  empresa_id uuid primary key references public.empresas(id),
  ig_id text,                                   -- conta do Instagram (token no Vault: guias_ig_token_<empresa>)
  publicar_ativo boolean not null default false,
  lembrete_ativo boolean not null default true, -- 18h: "amanhã está sem post"
  hora_padrao time not null default '11:00',
  seguidores integer,
  sincronizado_em timestamptz,
  erro_sincronizacao text,
  created_at timestamptz not null default now()
);
alter table public.social_config enable row level security;
create policy social_config_leitura on public.social_config for select to authenticated
  using (empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente'));
create policy social_config_edicao on public.social_config for update to authenticated
  using (empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente'))
  with check (empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente'));
revoke all on public.social_config from anon, authenticated;
grant select on public.social_config to authenticated;
-- a conta do Instagram não é editável pelo app
grant update (publicar_ativo, lembrete_ativo, hora_padrao) on public.social_config to authenticated;

insert into public.social_config (empresa_id, ig_id, publicar_ativo)
select empresa_id, ig_id, true from public.conteudos_guia_fontes
on conflict (empresa_id) do nothing;

-- 3. O que saiu no perfil ----------------------------------------------------
create table if not exists public.social_instagram_posts (
  empresa_id uuid not null references public.empresas(id),
  ig_media_id text not null,
  tipo text not null check (tipo in ('story', 'feed', 'reels')),
  legenda text,
  permalink text,
  capa_url text,
  publicado_em timestamptz not null,
  curtidas integer,
  comentarios integer,
  atualizado_em timestamptz not null default now(),
  primary key (empresa_id, ig_media_id)
);
create index if not exists social_instagram_posts_data_idx on public.social_instagram_posts (empresa_id, publicado_em desc);
alter table public.social_instagram_posts enable row level security;
create policy social_instagram_posts_leitura on public.social_instagram_posts for select to authenticated
  using (empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente'));
revoke all on public.social_instagram_posts from anon, authenticated;
grant select on public.social_instagram_posts to authenticated;

-- 4. Funções da Edge Function (só service_role) -------------------------------
create or replace function public.social_contas()
returns table (empresa_id uuid, ig_id text, token text, publicar_ativo boolean)
language sql stable security definer set search_path to 'public', 'vault' as $$
  select c.empresa_id, c.ig_id,
         (select decrypted_secret from vault.decrypted_secrets where name = 'guias_ig_token_' || c.empresa_id),
         c.publicar_ativo
    from social_config c
   where c.ig_id is not null and modulo_ativo(c.empresa_id, 'conteudo_social');
$$;

-- Reserva os posts da hora. Cada linha sai pra uma execução só (skip locked).
--  * passou de 6 h da hora: não publica atrasado (aviso de data velha), vira erro;
--  * 'publicando' parado há 10 min: a função morreu no meio e a Meta pode ter
--    publicado — nunca repete sozinho, o dono confere.
create or replace function public.social_reservar_vencidos(p_limite integer default 5)
returns setof public.posts_conteudo
language plpgsql security definer set search_path to 'public' as $$
begin
  update posts_conteudo set status = 'erro',
         erro = 'A publicação parou no meio. Confira no Instagram se saiu antes de tentar de novo.'
   where status = 'publicando' and reservado_em < now() - interval '10 minutes';

  update posts_conteudo set status = 'erro',
         erro = 'Passou mais de 6 horas do horário e não foi publicado. Escolha outro horário.'
   where status = 'aprovado' and canal in ('stories', 'feed') and agendado_para < now() - interval '6 hours';

  return query
  update posts_conteudo p set status = 'publicando', reservado_em = now(), tentativas = p.tentativas + 1
   where p.id in (
     select x.id from posts_conteudo x
       join social_config c on c.empresa_id = x.empresa_id and c.publicar_ativo and c.ig_id is not null
      where x.status = 'aprovado' and x.canal in ('stories', 'feed')
        and x.agendado_para <= now() and x.midia_url is not null
        and modulo_ativo(x.empresa_id, 'conteudo_social')
      order by x.agendado_para
      limit p_limite
      for update of x skip locked)
  returning p.*;
end $$;

-- Status do WhatsApp: na hora marcada avisa o dono (push com a arte pronta).
create or replace function public.social_avisar_status()
returns integer
language plpgsql security definer set search_path to 'public' as $$
declare r record; n integer := 0;
begin
  for r in
    update posts_conteudo p set status = 'avisado'
     where p.canal = 'status' and p.status = 'aprovado' and p.agendado_para <= now()
       and p.agendado_para > now() - interval '12 hours'
       and modulo_ativo(p.empresa_id, 'conteudo_social')
    returning p.id, p.empresa_id, p.grupo_id, p.titulo
  loop
    insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
    values (r.empresa_id, 'social_status', 'Hora do status do WhatsApp',
            '"' || coalesce(r.titulo, 'Post de hoje') || '" está pronto. Toque e compartilhe no status.',
            'posts_conteudo', r.grupo_id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- 18h: o post de amanhã está garantido?
create or replace function public.social_lembrete_diario()
returns integer
language plpgsql security definer set search_path to 'public' as $$
declare
  c record; n integer := 0;
  v_amanha date := (now() at time zone 'America/Sao_Paulo')::date + 1;
  v_prontos integer; v_pendentes integer; v_vazios integer;
begin
  for c in select empresa_id from social_config
            where lembrete_ativo and modulo_ativo(empresa_id, 'conteudo_social') loop
    select count(*) filter (where status = 'aprovado'), count(*) filter (where status = 'pendente_aprovacao')
      into v_prontos, v_pendentes
      from posts_conteudo
     where empresa_id = c.empresa_id and canal in ('stories', 'feed')
       and (agendado_para at time zone 'America/Sao_Paulo')::date = v_amanha;
    continue when v_prontos > 0;

    select count(*) into v_vazios
      from generate_series(v_amanha, v_amanha + 6, interval '1 day') d
     where not exists (select 1 from posts_conteudo p
                        where p.empresa_id = c.empresa_id and p.canal in ('stories', 'feed')
                          and p.status in ('aprovado', 'pendente_aprovacao')
                          and (p.agendado_para at time zone 'America/Sao_Paulo')::date = d::date);

    insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo)
    values (c.empresa_id, 'social_lembrete',
            case when v_pendentes > 0 then 'Falta aprovar o post de amanhã' else 'Amanhã está sem post' end,
            case when v_pendentes > 0 then 'A arte já está pronta em Redes Sociais. Sem o seu ok ela não vai ao ar.'
                 else v_vazios || case when v_vazios = 1 then ' dia vazio' else ' dias vazios' end
                      || ' na próxima semana. Em Redes Sociais, toque em "Completar a semana".' end,
            'posts_conteudo');
    n := n + 1;
  end loop;
  return n;
end $$;

revoke execute on function public.social_contas(), public.social_reservar_vencidos(integer),
  public.social_avisar_status(), public.social_lembrete_diario() from public, anon, authenticated;
grant execute on function public.social_contas(), public.social_reservar_vencidos(integer),
  public.social_avisar_status(), public.social_lembrete_diario() to service_role;

-- 5. Produtos pra "Completar a semana": mais vendidos em 60 dias, com foto e
-- estoque, que não apareceram na agenda nos últimos 21 dias. Um por família/marca
-- fica a cargo da tela (que também evita repetir categoria em dias seguidos).
create or replace function public.social_sugerir_produtos(p_limite integer default 14)
returns table (produto_id uuid, nome text, marca text, categoria text, imagem_url text, vendidos numeric)
language sql stable security definer set search_path to 'public' as $$
  select p.id, p.nome::text, p.marca::text, p.categoria::text, p.imagem_url::text, v.qtd
    from produtos p
    join lateral (
      select sum(i.quantidade)::numeric qtd
        from itens_pedido i join pedidos o on o.id = i.pedido_id
       where i.produto_id = p.id and o.empresa_id = p.empresa_id and o.status = 'entregue'
         and o.created_at > now() - interval '60 days') v on v.qtd > 0
   where p.empresa_id = get_empresa_id() and get_papel() in ('dono', 'gerente')
     and p.ativo and p.deleted_at is null and p.exibir_no_catalogo
     and coalesce(p.imagem_url, '') <> ''
     and exists (select 1 from estoque e where e.produto_id = p.id and e.quantidade_atual > 2)
     and not exists (select 1 from posts_conteudo c
                      where c.produto_id = p.id and c.empresa_id = p.empresa_id
                        and c.status not in ('recusado', 'cancelado')
                        and c.agendado_para > now() - interval '21 days')
   order by v.qtd desc
   limit least(p_limite, 60);
$$;
revoke execute on function public.social_sugerir_produtos(integer) from public, anon;
grant execute on function public.social_sugerir_produtos(integer) to authenticated;

-- 6. Push: avisos de redes sociais só pra dono/gerente --------------------------
do $$
declare v text; alvo text := '''guia_rascunho'']';
begin
  v := pg_get_functiondef('public.notificar_push_notificacao()'::regprocedure);
  if position('social_status' in v) = 0 then
    if (length(v) - length(replace(v, alvo, ''))) / length(alvo) <> 1 then
      raise exception 'notificar_push_notificacao mudou: lista de tipos restritos não encontrada';
    end if;
    execute replace(v, alvo, '''guia_rascunho'', ''social_status'', ''social_lembrete'', ''social_erro'']');
  end if;
end $$;

update public.modulos set nome = 'Redes Sociais',
  descricao = 'Calendário de posts, criação de artes com os produtos da loja e publicação automática no Instagram, com a sua aprovação.'
 where slug = 'conteudo_social';
