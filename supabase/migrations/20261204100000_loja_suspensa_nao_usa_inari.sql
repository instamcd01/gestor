-- INARI, 04/12 (decisão do Lucas): loja que não paga não usa nada da INARI.
-- 14 dias de teste -> 7 de carência (vale também depois do teste) -> suspensa.
-- Suspensa: (1) todo módulo conta como desligado (site some e recusa pedido,
-- atendente e campanhas param, catálogo não sincroniza) sem mexer em
-- empresa_modulos — pagou, volta igual; (2) o Gestor fica só leitura: o banco
-- recusa gravação feita por usuário logado (authenticated/anon) da loja.
-- n8n (conexão direta) e o servidor (service_role) não são barrados.
-- Nunca apaga dado. Delivery Pet e lojas internas: status 'interna', nada muda.
-- iFood/99: ainda não mexe (a desligar junto com a volta do aceite pro padrão
-- da plataforma, antes da 1ª suspensão possível = 21 dias após a 1ª loja).

create or replace function public.assinatura_situacao(p_empresa_id uuid)
 returns text
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce((
    select case
      when a.status = 'interna' then 'interna'
      when a.pago_ate is not null and a.pago_ate >= now() then 'ativa'
      when a.status = 'teste' and a.teste_fim >= now() then 'teste'
      when a.status = 'ativa' and a.pago_ate is not null
           and now() < a.pago_ate + make_interval(days => c.dias_carencia) then 'atrasada'
      -- 04/12: teste acabou sem pagamento -> mesma carência antes de suspender
      when a.status = 'teste' and a.teste_fim is not null
           and now() < a.teste_fim + make_interval(days => c.dias_carencia) then 'atrasada'
      else 'suspensa'
    end
    from assinaturas a cross join cobranca_config c
    where a.empresa_id = p_empresa_id
  ), 'sem_assinatura');
$function$;

create or replace function public.minha_assinatura()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select jsonb_build_object(
    'situacao', public.assinatura_situacao(get_empresa_id()),
    'plano', a.plano_slug,
    'plano_nome', p.nome,
    'preco_mensal', p.preco_mensal,
    'modulos_do_plano', p.modulos,
    'teste_fim', a.teste_fim,
    'pago_ate', a.pago_ate,
    'limite_carencia', case
      when a.pago_ate is not null then a.pago_ate + make_interval(days => c.dias_carencia)
      when a.status = 'teste' and a.teste_fim is not null then a.teste_fim + make_interval(days => c.dias_carencia)
    end,
    'cobranca_automatica', a.mp_preapproval_id is not null and a.status = 'ativa',
    'cancelada_em', a.cancelada_em,
    'planos', (select jsonb_agg(jsonb_build_object('slug', pl.slug, 'nome', pl.nome, 'descricao', pl.descricao,
                  'preco_mensal', pl.preco_mensal, 'modulos', pl.modulos) order by pl.ordem)
               from planos pl where pl.ativo and pl.publico)
  )
  from (select get_empresa_id() id) e
  left join assinaturas a on a.empresa_id = e.id
  left join planos p on p.slug = a.plano_slug
  cross join cobranca_config c
  where e.id is not null;
$function$;

-- (1) módulo só vale com a loja podendo operar
create or replace function public.modulo_ativo(p_empresa_id uuid, p_slug text)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (
    select 1 from public.empresa_modulos
    where empresa_id = p_empresa_id and modulo_slug = p_slug and ativo
  ) and public.loja_pode_operar(p_empresa_id);
$function$;

-- (2) só leitura pra usuário da loja suspensa
create or replace function public._bloquear_escrita_loja_suspensa()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_role text;
  v_emp uuid;
begin
  v_role := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'role', '');
  if v_role not in ('authenticated', 'anon') then
    return coalesce(NEW, OLD);
  end if;
  if TG_OP = 'DELETE' then v_emp := OLD.empresa_id; else v_emp := NEW.empresa_id; end if;
  if v_emp is not null and public.assinatura_situacao(v_emp) = 'suspensa' then
    raise exception 'LOJA_SUSPENSA: a assinatura desta loja está suspensa. Para voltar a usar, regularize em Configurações > Minha assinatura.'
      using errcode = 'P0001';
  end if;
  return coalesce(NEW, OLD);
end;
$function$;

revoke all on function public._bloquear_escrita_loja_suspensa() from public, anon, authenticated;

do $$
declare r record;
begin
  for r in
    select c.relname
    from pg_class c
    join pg_attribute a on a.attrelid = c.oid and a.attname = 'empresa_id' and not a.attisdropped
    where c.relnamespace = 'public'::regnamespace
      and c.relkind in ('r', 'p')
      and not c.relispartition
      and c.relname not in ('assinaturas', 'pagamentos_assinatura')
  loop
    execute format('drop trigger if exists trg_loja_suspensa_so_leitura on public.%I', r.relname);
    execute format('create trigger trg_loja_suspensa_so_leitura before insert or update or delete on public.%I
                    for each row execute function public._bloquear_escrita_loja_suspensa()', r.relname);
  end loop;
end $$;
