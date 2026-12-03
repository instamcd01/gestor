-- INARI (03/12) — 99Food: a loja conecta sozinha (autorização self-service da 99).
--
-- Fluxo:
--  1. Dono/gerente toca "Conectar 99Food" → food99_conexao_iniciar(): a INARI pede à 99 o link de
--     autorização (POST /v1/auth/authorizationpage/getUrl, só app_id; vale 7 dias, guardado 6 dias).
--  2. O super-admin da loja abre o link logado no painel da 99 e clica "Autorizar".
--  3. A 99 manda o aviso shopBindStatus (appShopIDList, bindStatus bind/unbind) → o webhook do n8n
--     grava em eventos_sistema ('99food_evento_shopBindStatus').
--  4. food99_processar_conexoes() (cron 1 min) busca token e detalhes da loja autorizada (nome,
--     endereço, telefone) e atribui à loja da INARI que está esperando (uma só; se houver várias,
--     desempata pelo telefone; senão avisa o admin).
--  5. O dono vê "A 99 autorizou: <nome>, <endereço>. É a sua?" → food99_conexao_confirmar(true)
--     cria o cadastro (empresa_marketplace_config). A partir daí food99_manter_tokens renova o token,
--     food99_verificar_conexao vigia, e o robô põe a aceitação de pedidos em "só API" (método 2).
--
-- Segurança: o segredo do app é da plataforma (dá token de QUALQUER loja do app) → fica em
-- food99_app, que nenhuma loja lê. Cadastro de loja nova fica com api_secret vazio; quem precisa
-- usa coalesce com food99_app. Gatilho impede a loja de mudar o código da loja da 99 / app / segredo
-- pelo app (senão poderia apontar pra loja de outra e receber os pedidos dela).

-- ── App da plataforma ────────────────────────────────────────────────────────────────────────
create table if not exists public.food99_app (
  app_id text primary key,
  app_secret text not null,
  link text,
  link_em timestamptz,
  link_req bigint,
  link_req_em timestamptz,
  link_erro text,
  eventos_ate timestamptz not null default now()
);
alter table public.food99_app enable row level security;
revoke all on public.food99_app from public, anon, authenticated;

-- App de produção INARI: segredo copiado do cadastro atual (não fica escrito na migration).
insert into public.food99_app (app_id, app_secret)
select c.api_key, c.api_secret
  from public.empresa_marketplace_config c
 where c.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595'
   and c.api_key = '5764607674690308143' and coalesce(c.api_secret, '') <> ''
 limit 1
on conflict (app_id) do nothing;

-- ── Lojas autorizadas pela 99 (o que chegou no shopBindStatus) ───────────────────────────────
create table if not exists public.food99_vinculo (
  app_shop_id text primary key,
  app_id text not null,
  status text not null default 'novo'
    check (status in ('novo', 'buscando', 'pronto', 'sem_dono', 'atribuido', 'desvinculado', 'erro')),
  recebido_em timestamptz not null default now(),
  token_req bigint,
  token text,
  detalhe_req bigint,
  req_em timestamptz,
  tentativas int not null default 0,
  shop_id text,
  nome text,
  endereco text,
  telefones text[],
  empresa_id uuid references public.empresas(id),
  alerta_em timestamptz,
  erro text,
  atualizado_em timestamptz not null default now()
);
alter table public.food99_vinculo enable row level security;
revoke all on public.food99_vinculo from public, anon, authenticated;

-- ── Pedido de conexão de cada loja da INARI ──────────────────────────────────────────────────
create table if not exists public.food99_conexao (
  empresa_id uuid primary key references public.empresas(id),
  status text not null default 'aguardando'
    check (status in ('aguardando', 'confirmar', 'conectando', 'conectada', 'recusada', 'expirada', 'desvinculada')),
  iniciado_em timestamptz not null default now(),
  iniciado_por uuid,
  expira_em timestamptz not null default now() + interval '7 days',
  app_shop_id text,
  confirmar_req bigint,
  confirmar_em timestamptz,
  erro text,
  atualizado_em timestamptz not null default now()
);
alter table public.food99_conexao enable row level security;
revoke all on public.food99_conexao from public, anon, authenticated;

-- ── Trava do cadastro da 99 contra edição pelo app ───────────────────────────────────────────
create or replace function public.food99_config_trava()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.marketplace_id <> 'e11ec855-6936-410d-a56a-635adebfe595'::uuid then
    return new;
  end if;
  if coalesce(current_setting('inari.food99_conexao', true), '') = '1'
     or coalesce(auth.role(), '') not in ('authenticated', 'anon') then
    return new;  -- funções da conexão / service role / n8n
  end if;
  if tg_op = 'INSERT' then
    if coalesce(new.id_loja_plataforma, '') <> '' or coalesce(new.api_key, '') <> '' or coalesce(new.api_secret, '') <> '' then
      raise exception 'A 99Food é conectada pelo botão "Conectar 99Food" (não dá pra digitar os códigos)';
    end if;
    return new;
  end if;
  -- UPDATE: o app reenvia os campos que leu ('' no lugar de nulo) → mantém os valores guardados.
  if coalesce(new.id_loja_plataforma, '') is distinct from coalesce(old.id_loja_plataforma, '')
     or coalesce(new.api_key, '') is distinct from coalesce(old.api_key, '')
     or coalesce(new.api_secret, '') is distinct from coalesce(old.api_secret, '') then
    raise exception 'A 99Food é conectada pelo botão "Conectar 99Food" (não dá pra mudar os códigos por aqui)';
  end if;
  new.id_loja_plataforma := old.id_loja_plataforma;
  new.api_key := old.api_key;
  new.api_secret := old.api_secret;
  return new;
end $$;
revoke all on function public.food99_config_trava() from public, anon, authenticated;
drop trigger if exists food99_config_trava on public.empresa_marketplace_config;
create trigger food99_config_trava before insert or update on public.empresa_marketplace_config
  for each row execute function public.food99_config_trava();

-- Uma loja da 99 só pode estar ligada a uma loja da INARI.
create unique index if not exists empresa_marketplace_config_food99_loja_unica
  on public.empresa_marketplace_config (id_loja_plataforma)
  where marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' and ativo and coalesce(id_loja_plataforma, '') <> '';

-- ── Token: segredo do cadastro ou, se vazio, o do app da plataforma ──────────────────────────
do $$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('public.food99_manter_tokens()'::regprocedure);
  v_novo := replace(v_def,
    'select empresa_id, api_key, api_secret, id_loja_plataforma',
    'select empresa_id, api_key, coalesce(nullif(api_secret, ''''), (select a.app_secret from food99_app a where a.app_id = api_key)) as api_secret, id_loja_plataforma');
  if v_novo = v_def then
    raise exception 'food99_manter_tokens: trecho do select não encontrado';
  end if;
  execute v_novo;
end $$;

-- ── Helpers ──────────────────────────────────────────────────────────────────────────────────
create or replace function public.food99_resposta(p_req bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare r record;
begin
  if p_req is null then return null; end if;
  select * into r from net._http_response where id = p_req;
  if not found then return null; end if;  -- ainda sem resposta
  begin
    return coalesce(nullif(r.content, '')::jsonb, jsonb_build_object('errno', -1, 'errmsg', coalesce(r.error_msg, 'HTTP ' || r.status_code)));
  exception when others then
    return jsonb_build_object('errno', -1, 'errmsg', left(coalesce(r.content, r.error_msg, 'resposta inválida'), 300));
  end;
end $$;
revoke all on function public.food99_resposta(bigint) from public, anon, authenticated;

create or replace function public.food99_so_digitos(p text)
returns text language sql immutable as $$ select right(regexp_replace(coalesce(p, ''), '\D', '', 'g'), 8) $$;

-- Pede o link à 99 (assíncrono, pg_net). Reaproveita link com menos de 6 dias.
create or replace function public.food99_pedir_link()
returns void language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare a record;
begin
  select * into a from food99_app order by app_id limit 1;
  if not found then return; end if;
  if a.link is not null and a.link_em > now() - interval '6 days' then return; end if;
  if a.link_req is not null and a.link_req_em > now() - interval '1 minute' then return; end if;
  update food99_app set
    link_req = net.http_post(
      url := 'https://openapi.99food.com/v1/auth/authorizationpage/getUrl',
      headers := '{"Content-Type": "application/json"}'::jsonb,
      body := jsonb_build_object('app_id', a.app_id::numeric),
      timeout_milliseconds := 20000),
    link_req_em = now()
  where app_id = a.app_id;
end $$;
revoke all on function public.food99_pedir_link() from public, anon, authenticated;

-- Lê a resposta do link, se chegou.
create or replace function public.food99_ler_link()
returns void language plpgsql security definer set search_path to 'public' as $$
declare a record; v jsonb;
begin
  for a in select * from food99_app where link_req is not null loop
    v := food99_resposta(a.link_req);
    if v is null then
      if a.link_req_em < now() - interval '2 minutes' then
        update food99_app set link_req = null, link_erro = 'sem resposta da 99' where app_id = a.app_id;
      end if;
      continue;
    end if;
    if coalesce((v ->> 'errno')::int, -1) = 0 and coalesce(v -> 'data' ->> 'url', '') <> '' then
      update food99_app set link = v -> 'data' ->> 'url', link_em = now(), link_req = null, link_erro = null where app_id = a.app_id;
    else
      update food99_app set link_req = null, link_erro = left(coalesce(v ->> 'errmsg', v::text), 300) where app_id = a.app_id;
    end if;
  end loop;
end $$;
revoke all on function public.food99_ler_link() from public, anon, authenticated;

-- ── Robô (cron 1 min) ────────────────────────────────────────────────────────────────────────
create or replace function public.food99_processar_conexoes()
returns integer language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  c_food99 constant uuid := 'e11ec855-6936-410d-a56a-635adebfe595';
  a record; e record; v record; cx record; t record;
  v_resp jsonb; v_id text; v_ate timestamptz; v_n int := 0;
  v_cands uuid[]; v_tel uuid[];
begin
  perform food99_ler_link();
  select * into a from food99_app order by app_id limit 1;
  if not found then return 0; end if;

  -- 1. Avisos novos de vínculo/desvínculo
  v_ate := a.eventos_ate;
  for e in select id, dados, created_at from eventos_sistema
            where tipo_evento = '99food_evento_shopBindStatus' and created_at > a.eventos_ate
            order by created_at loop
    v_ate := greatest(v_ate, e.created_at);
    for v_id in select jsonb_array_elements_text(coalesce(e.dados -> 'appShopIDList', '[]'::jsonb)) loop
      if coalesce(e.dados ->> 'bindStatus', '') = 'unbind' then
        update food99_vinculo set status = 'desvinculado', atualizado_em = now() where app_shop_id = v_id;
        for cx in select c.empresa_id from empresa_marketplace_config c
                   where c.marketplace_id = c_food99 and c.ativo and c.id_loja_plataforma = v_id loop
          perform set_config('inari.food99_conexao', '1', true);
          update empresa_marketplace_config set ativo = false, updated_at = now()
           where empresa_id = cx.empresa_id and marketplace_id = c_food99;
          perform set_config('inari.food99_conexao', '', true);
          update food99_conexao set status = 'desvinculada', atualizado_em = now() where empresa_id = cx.empresa_id;
          insert into notificacoes (empresa_id, tipo, titulo, mensagem)
          values (cx.empresa_id, 'marketplace_loja_desconectada', '99Food desconectada',
                  'A sua loja foi desvinculada da INARI no painel da 99. Os pedidos da 99 param de entrar aqui. '
                  || 'Pra voltar, use "Conectar 99Food" em Configurações › Integrar com Plataformas.');
          v_n := v_n + 1;
        end loop;
      else
        insert into food99_vinculo (app_shop_id, app_id) values (v_id, a.app_id)
        on conflict (app_shop_id) do update
          set status = 'novo', tentativas = 0, erro = null, token = null, token_req = null, detalhe_req = null,
              empresa_id = null, alerta_em = null, recebido_em = now(), atualizado_em = now()
          where food99_vinculo.status in ('desvinculado', 'erro', 'sem_dono');
        v_n := v_n + 1;
      end if;
    end loop;
  end loop;
  update food99_app set eventos_ate = v_ate where app_id = a.app_id and v_ate > eventos_ate;

  -- 2. Loja autorizada já ligada (ex.: a própria Delivery Pet re-autorizada) → nada a fazer
  update food99_vinculo vv set status = 'atribuido', empresa_id = c.empresa_id, atualizado_em = now()
    from empresa_marketplace_config c
   where vv.status in ('novo', 'buscando', 'pronto', 'sem_dono') and c.marketplace_id = c_food99 and c.ativo
     and c.id_loja_plataforma = vv.app_shop_id;

  -- 3. Busca token e detalhes da loja autorizada (nome, endereço, telefone)
  for v in select * from food99_vinculo where status in ('novo', 'buscando') for update skip locked loop
    if v.status = 'novo' then
      if v.req_em is not null and v.req_em > now() - interval '2 minutes' * greatest(v.tentativas, 1) then continue; end if;
      update food99_vinculo set status = 'buscando', req_em = now(), tentativas = tentativas + 1, atualizado_em = now(),
        token_req = net.http_get(url := 'https://openapi.99food.com/v1/auth/authtoken/get',
          params := jsonb_build_object('app_id', a.app_id, 'app_secret', a.app_secret, 'app_shop_id', v.app_shop_id))
       where app_shop_id = v.app_shop_id;
      continue;
    end if;
    -- buscando
    if v.detalhe_req is null then
      v_resp := food99_resposta(v.token_req);
      if v_resp is null then
        if v.req_em < now() - interval '2 minutes' then
          update food99_vinculo set status = 'novo', erro = 'sem resposta da 99 (token)' where app_shop_id = v.app_shop_id;
        end if;
        continue;
      end if;
      if coalesce((v_resp ->> 'errno')::int, -1) = 0 and coalesce(v_resp -> 'data' ->> 'auth_token', '') <> '' then
        update food99_vinculo set token = v_resp -> 'data' ->> 'auth_token', req_em = now(),
          detalhe_req = net.http_post(url := 'https://openapi.99food.com/v1/shop/shop/detail',
            headers := '{"Content-Type": "application/json"}'::jsonb,
            body := jsonb_build_object('auth_token', v_resp -> 'data' ->> 'auth_token'), timeout_milliseconds := 20000)
         where app_shop_id = v.app_shop_id;
      else
        update food99_vinculo set status = case when v.tentativas >= 5 then 'erro' else 'novo' end,
               erro = 'token: ' || left(coalesce(v_resp ->> 'errmsg', v_resp::text), 250), atualizado_em = now()
         where app_shop_id = v.app_shop_id;
      end if;
      continue;
    end if;
    v_resp := food99_resposta(v.detalhe_req);
    if v_resp is null then
      if v.req_em < now() - interval '2 minutes' then
        update food99_vinculo set status = 'novo', detalhe_req = null, erro = 'sem resposta da 99 (detalhe)' where app_shop_id = v.app_shop_id;
      end if;
      continue;
    end if;
    if coalesce((v_resp ->> 'errno')::int, -1) = 0 then
      update food99_vinculo set status = 'pronto', erro = null, atualizado_em = now(),
             shop_id = v_resp -> 'data' ->> 'shop_id',
             nome = v_resp -> 'data' ->> 'name',
             endereco = v_resp -> 'data' ->> 'addr',
             telefones = (select array_agg(coalesce(p ->> 'calling_code', '') || coalesce(p ->> 'phone', ''))
                            from jsonb_array_elements(coalesce(v_resp -> 'data' -> 'shop_phone', '[]'::jsonb)) p)
       where app_shop_id = v.app_shop_id;
    else
      update food99_vinculo set status = case when v.tentativas >= 5 then 'erro' else 'novo' end, detalhe_req = null,
             erro = 'detalhe: ' || left(coalesce(v_resp ->> 'errmsg', v_resp::text), 250), atualizado_em = now()
       where app_shop_id = v.app_shop_id;
    end if;
  end loop;

  -- Falhou 5 vezes → avisa o admin uma vez
  for v in select * from food99_vinculo where status = 'erro' and alerta_em is null loop
    perform registrar_alerta_sistema('99Food: loja autorizada sem detalhes',
      'A 99 avisou que a loja ' || v.app_shop_id || ' autorizou o app INARI, mas não consegui o token/detalhes: ' || coalesce(v.erro, '?'));
    update food99_vinculo set alerta_em = now() where app_shop_id = v.app_shop_id;
  end loop;

  -- 4. Pedidos de conexão vencidos
  update food99_conexao set status = 'expirada', atualizado_em = now()
   where status = 'aguardando' and expira_em < now();

  -- 5. Atribui a loja autorizada à loja da INARI que está esperando
  for v in select * from food99_vinculo where status in ('pronto', 'sem_dono') loop
    select array_agg(empresa_id) into v_cands from food99_conexao where status = 'aguardando' and expira_em > now();
    if coalesce(array_length(v_cands, 1), 0) > 1 then
      select array_agg(cx2.empresa_id) into v_tel
        from food99_conexao cx2 join empresas em on em.id = cx2.empresa_id
       where cx2.empresa_id = any(v_cands) and food99_so_digitos(em.telefone) <> ''
         and exists (select 1 from unnest(coalesce(v.telefones, '{}')) tf where food99_so_digitos(tf) = food99_so_digitos(em.telefone));
      v_cands := case when coalesce(array_length(v_tel, 1), 0) = 1 then v_tel else null end;
    end if;
    if coalesce(array_length(v_cands, 1), 0) = 1 then
      update food99_vinculo set status = 'atribuido', empresa_id = v_cands[1], atualizado_em = now() where app_shop_id = v.app_shop_id;
      update food99_conexao set status = 'confirmar', app_shop_id = v.app_shop_id, erro = null, atualizado_em = now()
       where empresa_id = v_cands[1];
      insert into notificacoes (empresa_id, tipo, titulo, mensagem)
      values (v_cands[1], 'marketplace_loja_reconectada', '99Food: confirme a sua loja',
              'A 99 autorizou a loja "' || coalesce(v.nome, v.app_shop_id) || '". Abra Configurações › Integrar com Plataformas › 99Food e confirme se é a sua.');
      v_n := v_n + 1;
    elsif v.status = 'pronto' then
      update food99_vinculo set status = 'sem_dono', atualizado_em = now() where app_shop_id = v.app_shop_id;
      if v.alerta_em is null then
        perform registrar_alerta_sistema('99Food: loja autorizada sem dono na INARI',
          'A loja "' || coalesce(v.nome, '?') || '" (' || v.app_shop_id || ', ' || coalesce(v.endereco, 'sem endereço')
          || ') autorizou o app INARI, mas não achei qual loja da INARI pediu (nenhuma ou mais de uma esperando). Ligar à mão.');
        update food99_vinculo set alerta_em = now() where app_shop_id = v.app_shop_id;
      end if;
    end if;
  end loop;

  -- 6. Conectando: quando o token da loja existir, põe a aceitação de pedidos em "só API" (método 2)
  for cx in select * from food99_conexao where status = 'conectando' loop
    select * into t from food99_token where empresa_id = cx.empresa_id;
    if cx.confirmar_req is not null then
      v_resp := food99_resposta(cx.confirmar_req);
      if v_resp is null then
        if cx.confirmar_em < now() - interval '2 minutes' then
          update food99_conexao set confirmar_req = null, erro = 'sem resposta da 99 (método de aceite)' where empresa_id = cx.empresa_id;
        end if;
        continue;
      end if;
      if coalesce((v_resp ->> 'errno')::int, -1) = 0 then
        update food99_conexao set status = 'conectada', confirmar_req = null, erro = null, atualizado_em = now() where empresa_id = cx.empresa_id;
        insert into notificacoes (empresa_id, tipo, titulo, mensagem)
        values (cx.empresa_id, 'marketplace_loja_reconectada', '99Food conectada',
                'Pronto! Os pedidos da 99 passam a entrar na INARI e são aceitos por aqui. Próximo passo: catálogo e entrega da 99.');
        v_n := v_n + 1;
      else
        update food99_conexao set confirmar_req = null, atualizado_em = now(),
               erro = 'método de aceite: ' || left(coalesce(v_resp ->> 'errmsg', v_resp::text), 250)
         where empresa_id = cx.empresa_id;
      end if;
      continue;
    end if;
    if t.auth_token is null or t.expira_em <= now() then continue; end if;
    if cx.confirmar_em is not null and cx.confirmar_em > now() - interval '5 minutes' then continue; end if;
    update food99_conexao set confirmar_em = now(),
      confirmar_req = net.http_post(url := 'https://openapi.99food.com/v1/shop/shop/setconfirmmethod',
        headers := '{"Content-Type": "application/json"}'::jsonb,
        body := jsonb_build_object('auth_token', t.auth_token, 'order_confirm_method', 2), timeout_milliseconds := 20000)
     where empresa_id = cx.empresa_id;
  end loop;

  return v_n;
end $$;
revoke all on function public.food99_processar_conexoes() from public, anon, authenticated;

-- ── Funções da tela (dono/gerente) ───────────────────────────────────────────────────────────
create or replace function public.food99_conexao_estado()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  v_emp uuid := get_empresa_id();
  cfg record; cx record; vv record; a record; st record;
begin
  if v_emp is null then raise exception 'Sem loja'; end if;
  perform food99_ler_link();
  select * into cfg from empresa_marketplace_config
   where empresa_id = v_emp and marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' and ativo and coalesce(id_loja_plataforma, '') <> '';
  select * into cx from food99_conexao where empresa_id = v_emp;
  select * into st from food99_loja_status where empresa_id = v_emp;
  select * into vv from food99_vinculo where app_shop_id = cx.app_shop_id;  -- sem linha = campos nulos
  select * into a from food99_app order by app_id limit 1;
  return jsonb_build_object(
    'status', case when cfg.empresa_id is not null and coalesce(cx.status, 'conectada') not in ('conectando') then 'conectada'
                   when cx.status = 'aguardando' and a.link is null then 'gerando'
                   else coalesce(cx.status, 'nenhuma') end,
    'link', case when cx.status = 'aguardando' then a.link end,
    'link_erro', case when cx.status = 'aguardando' and a.link is null then a.link_erro end,
    'expira_em', cx.expira_em,
    'loja_nome', vv.nome,
    'loja_endereco', vv.endereco,
    'app_shop_id', coalesce(cfg.id_loja_plataforma, cx.app_shop_id),
    'sub_biz_status', st.sub_biz_status,
    'biz_status', st.biz_status,
    'erro', cx.erro
  );
end $$;
revoke all on function public.food99_conexao_estado() from public, anon;
grant execute on function public.food99_conexao_estado() to authenticated;

create or replace function public.food99_conexao_iniciar()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_emp uuid := get_empresa_id();
begin
  if v_emp is null or coalesce(get_papel(), '') not in ('dono', 'gerente') then
    raise exception 'Só o dono ou gerente da loja pode conectar a 99Food';
  end if;
  if not exists (select 1 from food99_app) then
    raise exception 'A conexão com a 99Food ainda não está liberada na plataforma';
  end if;
  if exists (select 1 from empresa_marketplace_config where empresa_id = v_emp
               and marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' and ativo and coalesce(id_loja_plataforma, '') <> '') then
    raise exception 'A 99Food já está conectada nesta loja';
  end if;
  insert into food99_conexao (empresa_id, status, iniciado_em, iniciado_por, expira_em, app_shop_id, erro, confirmar_req, confirmar_em)
  values (v_emp, 'aguardando', now(), auth.uid(), now() + interval '7 days', null, null, null, null)
  on conflict (empresa_id) do update set status = 'aguardando', iniciado_em = now(), iniciado_por = auth.uid(),
    expira_em = now() + interval '7 days', app_shop_id = null, erro = null, confirmar_req = null, confirmar_em = null, atualizado_em = now();
  perform food99_pedir_link();
  return food99_conexao_estado();
end $$;
revoke all on function public.food99_conexao_iniciar() from public, anon;
grant execute on function public.food99_conexao_iniciar() to authenticated;

create or replace function public.food99_conexao_confirmar(p_e_minha boolean)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  v_emp uuid := get_empresa_id();
  cx record; a record;
begin
  if v_emp is null or coalesce(get_papel(), '') not in ('dono', 'gerente') then
    raise exception 'Só o dono ou gerente da loja pode conectar a 99Food';
  end if;
  select * into cx from food99_conexao where empresa_id = v_emp for update;
  if cx.status is distinct from 'confirmar' or cx.app_shop_id is null then
    raise exception 'Não há loja da 99 esperando confirmação';
  end if;
  if not p_e_minha then
    update food99_conexao set status = 'recusada', atualizado_em = now() where empresa_id = v_emp;
    update food99_vinculo set status = 'sem_dono', empresa_id = null, alerta_em = now(), atualizado_em = now()
     where app_shop_id = cx.app_shop_id;
    perform registrar_alerta_sistema('99Food: loja recusou a autorização',
      'A loja da INARI ' || v_emp || ' disse que a loja da 99 ' || cx.app_shop_id || ' não é dela. Conferir à mão.');
    return food99_conexao_estado();
  end if;
  if exists (select 1 from empresa_marketplace_config where marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595'
               and ativo and id_loja_plataforma = cx.app_shop_id and empresa_id <> v_emp) then
    raise exception 'Esta loja da 99 já está ligada a outra loja da INARI';
  end if;
  select * into a from food99_app order by app_id limit 1;
  perform set_config('inari.food99_conexao', '1', true);
  insert into empresa_marketplace_config (empresa_id, marketplace_id, ativo, id_loja_plataforma, api_key, api_secret)
  values (v_emp, 'e11ec855-6936-410d-a56a-635adebfe595', true, cx.app_shop_id, a.app_id, null)
  on conflict (empresa_id, marketplace_id) do update
    set ativo = true, id_loja_plataforma = excluded.id_loja_plataforma, api_key = excluded.api_key, api_secret = null, updated_at = now();
  perform set_config('inari.food99_conexao', '', true);  -- libera só esta gravação
  update food99_conexao set status = 'conectando', erro = null, atualizado_em = now() where empresa_id = v_emp;
  return food99_conexao_estado();
end $$;
revoke all on function public.food99_conexao_confirmar(boolean) from public, anon;
grant execute on function public.food99_conexao_confirmar(boolean) to authenticated;

select cron.schedule('food99-conexoes', '* * * * *', 'select public.food99_processar_conexoes()');
