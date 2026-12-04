-- INARI (04/12) — token de notificação do site é por LOJA, não por pessoa.
-- Achado no teste da loja nova: o mesmo cliente com o site da DP e o da Pet Teste
-- instalados recebia o aviso do pedido da Pet Teste também pelo app da DP (com a
-- logo da DP). Campanha de uma loja também chegaria pelo site de outra.
-- Cada site (domínio) tem o próprio token; agora o token guarda a loja onde foi
-- ativado e todo envio filtra pela loja. DP: todos os tokens de antes = DP.

alter table public.push_tokens
  add column if not exists empresa_id uuid references public.empresas(id) on delete cascade;
create index if not exists push_tokens_usuario_empresa_idx on public.push_tokens (auth_user_id, empresa_id);

-- Antes de hoje só a DP tinha site com cliente ativando aviso; o token criado no
-- teste de 04/12 (site da Pet Teste E2E) vai pra ela.
update public.push_tokens set empresa_id = '15b4be8a-8fc6-4e0f-9707-d2f98b95ce25'
  where empresa_id is null and token like 'd1_zky-RWw1M%';
update public.push_tokens set empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4'
  where empresa_id is null;

-- Registrar com a loja. p_empresa_id opcional só pra aba antiga aberta (JS de
-- antes): aí mantém a loja que o token já tinha (token novo fica sem loja e não
-- recebe nada até a próxima visita, que registra de novo com a loja).
drop function if exists public.registrar_push_token(text, text);
create or replace function public.registrar_push_token(p_token text, p_plataforma text, p_empresa_id uuid default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'Usuário não autenticado';
  end if;
  if p_plataforma not in ('android', 'ios', 'web') then
    raise exception 'Plataforma inválida: %', p_plataforma;
  end if;
  if p_token is null or length(trim(p_token)) = 0 then
    raise exception 'Token vazio';
  end if;
  if p_empresa_id is not null and not exists (select 1 from public.empresas where id = p_empresa_id) then
    raise exception 'Loja inválida';
  end if;

  insert into public.push_tokens (auth_user_id, token, plataforma, empresa_id)
  values (v_uid, p_token, p_plataforma, p_empresa_id)
  on conflict (token)
  do update set auth_user_id = excluded.auth_user_id,
                plataforma = excluded.plataforma,
                empresa_id = coalesce(excluded.empresa_id, push_tokens.empresa_id),
                atualizado_em = now();
end;
$$;
revoke all on function public.registrar_push_token(text, text, uuid) from public, anon;
grant execute on function public.registrar_push_token(text, text, uuid) to authenticated;

-- "Recebe notificação?" no Gestor: só token do site DESTA loja.
create or replace function public.recebe_push(c clientes)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select c.empresa_id = get_empresa_id() and exists (
    select 1
    from clientes g
    join push_tokens t on t.auth_user_id = g.auth_user_id and t.empresa_id = g.empresa_id
    where g.empresa_id = c.empresa_id
      and coalesce(g.pessoa_id, g.id) = coalesce(c.pessoa_id, c.id)
      and g.auth_user_id is not null
  );
$$;

-- Público da campanha de push: só token do site da loja da campanha.
create or replace function public._audiencia_push_campanha(p_empresa_id uuid, p_filtro jsonb)
returns table(cliente_id uuid, auth_user_id uuid, token text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  return query
  select distinct c.id, c.auth_user_id, pt.token
  from public.clientes c
  join public.push_tokens pt on pt.auth_user_id = c.auth_user_id and pt.empresa_id = p_empresa_id
  where c.empresa_id = p_empresa_id
    and c.deleted_at is null
    -- Permitir notificação no celular já é o consentimento pro push; marcar
    -- "só quem aceita marketing" restringe ainda mais.
    and (not coalesce((p_filtro->>'exigir_aceite_marketing')::boolean, false)
         or coalesce(c.aceita_marketing, false) = true)
    and (not (p_filtro ? 'segmento') or c.segmento = p_filtro->>'segmento')
    and (not (p_filtro ? 'cidade') or c.cidade = p_filtro->>'cidade')
    and (not (p_filtro ? 'dias_sem_comprar_min')
         or (c.ultima_compra is not null and extract(day from now() - c.ultima_compra) >= (p_filtro->>'dias_sem_comprar_min')::int))
    and (not (p_filtro ? 'saldo_petcash_min') or coalesce(c.saldo_petcash, 0) >= (p_filtro->>'saldo_petcash_min')::numeric)
    and (not (p_filtro ? 'especie_pet') or exists (
      select 1 from public.pets pe where pe.cliente_id = c.id and pe.especie = p_filtro->>'especie_pet'))
    and (not (p_filtro ? 'porte_pet') or exists (
      select 1 from public.pets pe where pe.cliente_id = c.id and pe.porte = p_filtro->>'porte_pet'))
    and (not (p_filtro ? 'categoria_comprada') or exists (
      select 1 from public.itens_pedido ip
      join public.pedidos pd on pd.id = ip.pedido_id
      join public.produtos pr on pr.id = ip.produto_id
      where pd.cliente_id = c.id and pr.categoria = p_filtro->>'categoria_comprada'))
    and (not (p_filtro ? 'produto_comprado') or exists (
      select 1 from public.itens_pedido ip
      join public.pedidos pd on pd.id = ip.pedido_id
      where pd.cliente_id = c.id and ip.produto_id = (p_filtro->>'produto_comprado')::uuid))
    and (
      not (p_filtro ? 'reaproveitar_view')
      or (p_filtro->>'reaproveitar_view' = 'inativos' and c.id in (select v.cliente_id from public.v_clientes_para_reativar v))
      or (p_filtro->>'reaproveitar_view' = 'prontos_recompra' and c.id in (select v.cliente_id from public.v_clientes_prontos_recompra v))
      or (p_filtro->>'reaproveitar_view' = 'aniversariantes_hoje' and c.id in (select v.cliente_id from public.v_aniversarios_clientes_hoje v))
    );
end;
$$;
