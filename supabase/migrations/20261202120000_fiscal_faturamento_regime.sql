-- 02/12/2026 — Faturamento do mês separado por regime (ICMS-ST × normal, PIS/COFINS monofásico)
-- calculado pelas VENDAS (pedidos entregues), não pelas notas. Serve pra meses sem NFC-e
-- (antes de 01/12/2026) e pra conferir contra o fiscal_resumo_mes. Usa a mesma regra do
-- emissor (fiscal_regra_item). O valor do pedido (já com desconto, sem o frete) é rateado
-- entre os itens pelo subtotal; o frete sai em linha própria.
-- Retorna jsonb único (evita o corte de 1000 linhas do PostgREST).
create or replace function public.fiscal_faturamento_regime(p_empresa uuid, p_mes date)
returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare
  v_ini timestamptz := (date_trunc('month', p_mes)::date)::timestamp at time zone 'America/Sao_Paulo';
  v_fim timestamptz := ((date_trunc('month', p_mes) + interval '1 month')::date)::timestamp at time zone 'America/Sao_Paulo';
  v jsonb;
begin
  if auth.uid() is not null and p_empresa is distinct from get_empresa_id() then raise exception 'outra loja'; end if;

  with ped as (
    select p.id, p.numero_sequencial, p.created_at, coalesce(p.canal_venda, 'outro') canal,
           coalesce(p.valor_total, 0) total, least(coalesce(p.valor_entrega, 0), coalesce(p.valor_total, 0)) frete
      from pedidos p
     where p.empresa_id = p_empresa and p.deleted_at is null and p.status = 'entregue'
       and p.created_at >= v_ini and p.created_at < v_fim
  ), it as (
    select pe.*, i.quantidade, coalesce(i.subtotal, 0) subtotal, pr.nome produto, pr.ncm, pr.csosn_fonte,
           fiscal_regra_item(pr.ncm, pr.csosn, pr.cfop, pr.cest) r,
           sum(coalesce(i.subtotal, 0)) over (partition by pe.id) soma,
           count(*) over (partition by pe.id) n
      from ped pe join itens_pedido i on i.pedido_id = pe.id left join produtos pr on pr.id = i.produto_id
  ), x as (
    select *, case when soma > 0 then (total - frete) * subtotal / soma else (total - frete) / n end valor,
           (r->>'csosn') = '500' st, (r->>'pis_cst') = '04' mono
      from it
  )
  select jsonb_build_object(
    'mes', to_char(p_mes, 'MM/YYYY'),
    'pedidos', (select count(*) from ped),
    'total', (select coalesce(sum(total), 0) from ped),
    'frete', (select coalesce(sum(frete), 0) from ped),
    'st', round(coalesce((select sum(valor) filter (where st) from x), 0), 2),
    'normal', round(coalesce((select sum(valor) filter (where not st) from x), 0), 2),
    'normal_monofasico', round(coalesce((select sum(valor) filter (where not st and mono) from x), 0), 2),
    'st_monofasico', round(coalesce((select sum(valor) filter (where st and mono) from x), 0), 2),
    'monofasico', round(coalesce((select sum(valor) filter (where mono) from x), 0), 2),
    'classificado_por_ncm', round(coalesce((select sum(valor) filter (where csosn_fonte is null) from x), 0), 2),
    'pedidos_sem_itens', (select count(*) from ped where not exists (select 1 from x where x.id = ped.id)),
    'canais', coalesce((
      select jsonb_agg(c order by c->>'canal') from (
        select jsonb_build_object('canal', pe.canal, 'pedidos', count(*), 'total', sum(pe.total), 'frete', sum(pe.frete),
          'st', round(coalesce((select sum(valor) from x where x.canal = pe.canal and x.st), 0), 2),
          'normal', round(coalesce((select sum(valor) from x where x.canal = pe.canal and not x.st), 0), 2),
          'monofasico', round(coalesce((select sum(valor) from x where x.canal = pe.canal and x.mono), 0), 2)) c
        from ped pe group by pe.canal) s), '[]'::jsonb),
    'itens', coalesce((
      select jsonb_agg(jsonb_build_object(
        'data', to_char(created_at at time zone 'America/Sao_Paulo', 'DD/MM/YYYY'), 'pedido', numero_sequencial, 'canal', canal,
        'produto', produto, 'ncm', ncm, 'csosn', r->>'csosn', 'cfop', r->>'cfop', 'pis_cst', r->>'pis_cst',
        'regime', case when st then 'ST' else 'Normal' end, 'monofasico', mono,
        'fonte', case when csosn_fonte is null then 'regra NCM' else 'nota de compra' end,
        'quantidade', quantidade, 'valor', round(valor, 2)) order by created_at, numero_sequencial)
      from x), '[]'::jsonb)
  ) into v;
  return v;
end $$;

revoke all on function public.fiscal_faturamento_regime(uuid, date) from public, anon;
grant execute on function public.fiscal_faturamento_regime(uuid, date) to authenticated, service_role;
