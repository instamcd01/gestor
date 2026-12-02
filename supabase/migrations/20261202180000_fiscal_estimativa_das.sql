-- 02/12/2026 — Estimativa da guia do Simples (DAS) pelo faturamento + guias que o contador emitiu.
-- Regra (Anexo I, comércio): alíquota efetiva = (RBT12 × nominal − parcela a deduzir) / RBT12,
-- repartida entre IRPJ/CSLL/COFINS/PIS/CPP(INSS)/ICMS. Receita com ICMS-ST não paga a fatia do ICMS.
-- ICMS no RJ: reduzido pela Lei 5.147/2007 (faixa 180–360 mil = 0,78%), do mesmo jeito que o
-- sistema do contador calcula (percentual de redução com 2 casas). Base de cálculo segue o que
-- o contador declarou em 11/2026: frete junto com a receita sem ST e monofásico NÃO separado.
-- RBT12: usa a receita declarada pelo contador (fiscal_apuracao_mes) quando houver; senão, as vendas.

create table if not exists public.fiscal_apuracao_mes (
  empresa_id uuid not null references empresas(id) on delete cascade,
  competencia date not null check (competencia = date_trunc('month', competencia)::date),
  receita_declarada numeric(12,2) not null,
  das_valor numeric(12,2),
  das_pago_em date,
  observacoes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, competencia)
);
comment on table public.fiscal_apuracao_mes is 'Receita bruta declarada no PGDAS (pelo contador) e a guia do DAS de cada mês. Base do RBT12 da estimativa (fiscal_estimativa_das).';
alter table public.fiscal_apuracao_mes enable row level security;
drop policy if exists fiscal_apuracao_leitura on public.fiscal_apuracao_mes;
create policy fiscal_apuracao_leitura on public.fiscal_apuracao_mes for select using (empresa_id = get_empresa_id());
drop policy if exists fiscal_apuracao_edicao on public.fiscal_apuracao_mes;
create policy fiscal_apuracao_edicao on public.fiscal_apuracao_mes for all using (empresa_id = get_empresa_id()) with check (empresa_id = get_empresa_id());

alter table public.fiscal_config add column if not exists pro_labore_mensal numeric(12,2);
comment on column public.fiscal_config.pro_labore_mensal is 'Pró-labore bruto do sócio (R$/mês). INSS de 11% sai numa guia separada (DCTFWeb/DARF), não no DAS.';

-- Próximo dia útil (ou anterior, se p_antecipa), pulando fim de semana e feriados nacionais fixos.
create or replace function public.fiscal_dia_util(p_data date, p_antecipa boolean default false)
returns date language plpgsql immutable as $$
declare d date := p_data;
begin
  while extract(isodow from d) in (6, 7)
     or to_char(d, 'MM-DD') in ('01-01', '04-21', '05-01', '09-07', '10-12', '11-02', '11-15', '11-20', '12-25') loop
    d := d + case when p_antecipa then -1 else 1 end;
  end loop;
  return d;
end $$;

create or replace function public.fiscal_estimativa_das(p_empresa uuid, p_mes date)
returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare
  v_mes date := date_trunc('month', p_mes)::date;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_reg jsonb;
  v_rbt12 numeric := 0;
  v_meses_vendas int := 0;
  v_nom numeric; v_pd numeric; v_faixa int; v_icms_rj numeric;
  v_ef numeric;
  v_rep numeric[];  -- IRPJ, CSLL, COFINS, PIS, CPP, ICMS (%)
  v_total numeric; v_st numeric; v_normal numeric;
  v_ef_icms numeric; v_red numeric; v_base_icms numeric;
  v_trib jsonb; v_icms numeric; v_fed numeric; v_das numeric;
  v_dias_mes int; v_dias_passados int; v_proj numeric;
  v_ap fiscal_apuracao_mes%rowtype;
  v_pl numeric;
  v_nomes text[] := array['IRPJ', 'CSLL', 'COFINS', 'PIS', 'INSS/CPP'];
  i int;
begin
  if auth.uid() is not null and p_empresa is distinct from get_empresa_id() then raise exception 'outra loja'; end if;

  -- RBT12: 12 meses anteriores (declarado pelo contador > vendas entregues)
  select coalesce(sum(coalesce(a.receita_declarada, v.total)), 0),
         count(*) filter (where a.receita_declarada is null and v.total is not null)
    into v_rbt12, v_meses_vendas
    from generate_series(v_mes - interval '12 months', v_mes - interval '1 month', interval '1 month') g(m)
    left join fiscal_apuracao_mes a on a.empresa_id = p_empresa and a.competencia = g.m::date
    left join lateral (
      select sum(p.valor_total) total from pedidos p
       where p.empresa_id = p_empresa and p.deleted_at is null and p.status = 'entregue'
         and p.created_at >= (g.m::date)::timestamp at time zone 'America/Sao_Paulo'
         and p.created_at < ((g.m + interval '1 month')::date)::timestamp at time zone 'America/Sao_Paulo') v on true;

  -- Anexo I (LC 123/2006, desde 2018) + ICMS reduzido do RJ (Lei 5.147/2007, red. Lei 6.106/2011)
  select f, n, d, r, icms into v_faixa, v_nom, v_pd, v_rep, v_icms_rj from (values
    (1, 4.0,  0::numeric,      array[5.5, 3.5, 12.74, 2.76, 41.5, 34.0], 0.70, 180000),
    (2, 7.3,  5940,            array[5.5, 3.5, 12.74, 2.76, 41.5, 34.0], 0.78, 360000),
    (3, 9.5,  13860,           array[5.5, 3.5, 12.74, 2.76, 42.0, 33.5], 0.99, 720000),
    (4, 10.7, 22500,           array[5.5, 3.5, 12.74, 2.76, 42.0, 33.5], 1.50, 1800000),
    (5, 14.3, 87300,           array[5.5, 3.5, 12.74, 2.76, 42.0, 33.5], null, 3600000),
    (6, 19.0, 378000,          array[13.5, 10.0, 28.27, 6.13, 42.1, 0.0], null, 4800000)
  ) t(f, n, d, r, icms, teto)
  where v_rbt12 <= teto order by f limit 1;
  if v_faixa is null then
    select 6, 19.0, 378000, array[13.5, 10.0, 28.27, 6.13, 42.1, 0.0], null::numeric into v_faixa, v_nom, v_pd, v_rep, v_icms_rj;
  end if;
  v_ef := case when v_rbt12 <= 0 or v_faixa = 1 then v_nom else (v_rbt12 * v_nom / 100 - v_pd) / v_rbt12 * 100 end;

  -- Faturamento do mês pelas vendas
  v_reg := fiscal_faturamento_regime(p_empresa, v_mes);
  v_total := coalesce((v_reg->>'total')::numeric, 0);
  v_st := coalesce((v_reg->>'st')::numeric, 0);
  v_normal := v_total - v_st;  -- sem ST + frete (como o contador declarou)

  -- Tributos federais + CPP: sobre toda a receita
  v_trib := '[]'::jsonb; v_fed := 0;
  for i in 1..5 loop
    v_trib := v_trib || jsonb_build_object('tributo', v_nomes[i],
      'valor', round(v_total * v_ef * v_rep[i] / 10000, 2));
    v_fed := v_fed + round(v_total * v_ef * v_rep[i] / 10000, 2);
  end loop;
  -- ICMS: só na receita sem ST, com a redução do RJ
  v_ef_icms := v_ef * v_rep[6] / 100;
  if v_icms_rj is not null and round(v_ef_icms, 2) > v_icms_rj then
    v_red := round((round(v_ef_icms, 2) - v_icms_rj) * 100 / round(v_ef_icms, 2), 2);
  else
    v_red := 0;
  end if;
  v_base_icms := round(v_normal * (1 - v_red / 100), 2);
  v_icms := round(v_base_icms * v_ef_icms / 100, 2);
  v_trib := v_trib || jsonb_build_object('tributo', 'ICMS', 'valor', v_icms);
  v_das := v_fed + v_icms;

  -- Mês em andamento: projeção pelo ritmo até ontem
  v_dias_mes := extract(day from (v_mes + interval '1 month' - interval '1 day'))::int;
  v_dias_passados := case when v_hoje >= (v_mes + interval '1 month')::date then v_dias_mes
                          when v_hoje < v_mes then 0
                          else (v_hoje - v_mes) end;  -- dias completos (hoje ainda não fechou)
  v_proj := case when v_dias_passados between 1 and v_dias_mes - 1
                 then round(v_das * v_dias_mes / v_dias_passados, 2) end;

  select * into v_ap from fiscal_apuracao_mes where empresa_id = p_empresa and competencia = v_mes;
  select pro_labore_mensal into v_pl from fiscal_config where empresa_id = p_empresa;

  return jsonb_build_object(
    'mes', to_char(v_mes, 'MM/YYYY'),
    'em_andamento', v_dias_passados < v_dias_mes,
    'dias_passados', v_dias_passados, 'dias_mes', v_dias_mes,
    'rbt12', round(v_rbt12, 2),
    'rbt12_meses_pelas_vendas', v_meses_vendas,
    'faixa', v_faixa, 'aliquota_nominal', v_nom, 'parcela_deduzir', v_pd,
    'aliquota_efetiva', round(v_ef, 4),
    'icms_rj', v_icms_rj, 'icms_reducao', v_red,
    'receita_total', v_total, 'receita_st', v_st, 'receita_sem_st', v_normal,
    'frete', coalesce((v_reg->>'frete')::numeric, 0),
    'monofasico', coalesce((v_reg->>'monofasico')::numeric, 0),
    'tributos', v_trib,
    'das_estimado', v_das,
    'das_projetado_mes', v_proj,
    'percentual_sobre_venda', case when v_total > 0 then round(v_das / v_total * 100, 2) end,
    'das_vencimento', fiscal_dia_util((v_mes + interval '1 month' + interval '19 days')::date, false),
    'das_declarado', v_ap.das_valor,
    'das_pago_em', v_ap.das_pago_em,
    'receita_declarada', v_ap.receita_declarada,
    'pro_labore', v_pl,
    'inss_pro_labore', case when v_pl is not null then round(v_pl * 0.11, 2) end,
    'inss_pro_labore_vencimento', fiscal_dia_util((v_mes + interval '1 month' + interval '19 days')::date, true),
    'teto_faixa_proxima', case v_faixa when 1 then 180000 when 2 then 360000 when 3 then 720000 when 4 then 1800000 when 5 then 3600000 else 4800000 end
  );
end $$;

revoke all on function public.fiscal_estimativa_das(uuid, date) from public, anon;
grant execute on function public.fiscal_estimativa_das(uuid, date) to authenticated, service_role;
