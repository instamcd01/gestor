-- Custos da Operação: lista item a item das despesas que entram no total
-- (mesmo filtro e mesmos meses inteiros do resumo). O resumo passa a somar
-- a partir desta lista, pra card e detalhamento nunca divergirem.

create or replace function public.listar_despesas_custos_operacao(p_empresa_id uuid, p_data_inicio date, p_data_fim date)
returns table(id uuid, descricao text, categoria text, valor numeric, valor_total numeric,
              data_vencimento date, status text, data_pagamento date, se_repete boolean, diluido boolean)
language sql
stable
set search_path to 'public'
as $$
  select d.id, d.descricao::text, coalesce(d.categoria, 'Sem categoria')::text,
         round(despesa_custo_no_periodo(d.valor, d.data_vencimento, d.diluir_meses, d.diluir_inicio,
                                        date_trunc('month', p_data_inicio)::date,
                                        (date_trunc('month', p_data_fim) + interval '1 month - 1 day')::date), 2),
         d.valor, d.data_vencimento, d.status::text, d.data_pagamento,
         despesa_se_repete(d), coalesce(d.diluir_meses, 1) > 1
  from despesas d
  where d.empresa_id = p_empresa_id
    and d.status <> 'cancelado'
    and d.deleted_at is null
    and (d.data_vencimento between date_trunc('month', p_data_inicio)::date
                               and (date_trunc('month', p_data_fim) + interval '1 month - 1 day')::date
         or coalesce(d.diluir_meses, 1) > 1)
    -- Mercadoria pra revenda vira custo quando é vendida (lucro do pedido);
    -- o DAS do mês já sai pedido a pedido (imposto_valor) — não contar 2x.
    and coalesce(d.categoria, '') not in ('Fornecedores', 'Mercadoria para revenda', 'Imposto do mês (DAS)');
$$;

grant execute on function public.listar_despesas_custos_operacao(uuid, date, date) to anon, authenticated, service_role;

create or replace function public.obter_resumo_custos_operacao(p_empresa_id uuid, p_data_inicio date, p_data_fim date)
 returns table(faturamento numeric, lucro_bruto numeric, custo_embalagem numeric, custo_maquininha numeric,
               custo_entrega numeric, custo_comissao_marketplace numeric, total_despesas_fixas numeric,
               lucro_liquido_real numeric, custo_imposto numeric,
               total_despesas_recorrentes numeric, total_despesas_unicas numeric,
               despesas_inicio date, despesas_fim date)
 language plpgsql
 set search_path to 'public'
as $function$
declare
  v_faturamento numeric; v_lucro_bruto numeric; v_embalagem numeric; v_maquininha numeric;
  v_entrega numeric; v_comissao numeric; v_imposto numeric;
  v_recorrentes numeric; v_unicas numeric;
  v_desp_ini date := date_trunc('month', p_data_inicio)::date;
  v_desp_fim date := (date_trunc('month', p_data_fim) + interval '1 month - 1 day')::date;
begin
  with base as (
    select
      p.valor_total as v_valor_total,
      p.lucro_bruto as v_lucro_bruto_pedido,
      coalesce(p.valor_entrega, 0) as v_valor_entrega,
      coalesce(p.desconto, 0) as v_desconto,
      coalesce(p.custo_embalagem_valor, 0) as v_custo_embalagem,
      coalesce(p.custo_entrega_valor, 0) as v_custo_entrega,
      coalesce(p.taxa_maquininha_valor, 0) as v_custo_maquininha,
      coalesce(p.imposto_valor, 0) as v_imposto_pedido,
      coalesce((p.metadata->>'mercadoPagoTaxa')::numeric, 0) as v_taxa_mp,
      (p.status in ('entregue', 'concluido') and p.status_pagamento = 'pago') as v_finalizado,
      p.marketplace_id as v_marketplace_id,
      coalesce(mp.taxa_comissao, 0) as v_taxa_comissao,
      coalesce(mp.taxa_gateway, 0) as v_taxa_gateway,
      coalesce(mp.incentivo_promocional_ifood, 0) as v_reembolso_promocao
    from pedidos p
    left join marketplace_pedidos mp on mp.pedido_id = p.id
    where p.empresa_id = p_empresa_id
      and p.status not in ('cancelado')
      and p.created_at::date between p_data_inicio and p_data_fim
  )
  select
    coalesce(sum(v_valor_total), 0),
    coalesce(sum(
      case
        when v_finalizado then v_lucro_bruto_pedido
        else v_lucro_bruto_pedido + v_valor_entrega - v_desconto - v_custo_embalagem - v_custo_entrega - v_custo_maquininha - v_taxa_mp
          - v_imposto_pedido
          - (case when v_marketplace_id is not null then v_taxa_comissao + v_taxa_gateway else 0 end)
          + (case when v_marketplace_id is not null then v_reembolso_promocao else 0 end)
      end
    ), 0),
    coalesce(sum(v_custo_embalagem), 0),
    coalesce(sum(v_custo_maquininha), 0),
    coalesce(sum(v_custo_entrega), 0),
    coalesce(sum(v_imposto_pedido), 0)
  into v_faturamento, v_lucro_bruto, v_embalagem, v_maquininha, v_entrega, v_imposto
  from base;

  select coalesce(sum(mp.taxa_comissao), 0) into v_comissao
  from marketplace_pedidos mp join pedidos p on p.id = mp.pedido_id
  where p.empresa_id = p_empresa_id and p.status not in ('cancelado')
    and p.created_at::date between p_data_inicio and p_data_fim;

  select coalesce(sum(l.valor) filter (where l.se_repete), 0),
         coalesce(sum(l.valor) filter (where not l.se_repete), 0)
  into v_recorrentes, v_unicas
  from listar_despesas_custos_operacao(p_empresa_id, p_data_inicio, p_data_fim) l;

  return query select v_faturamento, v_lucro_bruto, v_embalagem, v_maquininha, v_entrega,
    v_comissao, v_recorrentes + v_unicas, v_lucro_bruto - v_recorrentes - v_unicas, v_imposto,
    v_recorrentes, v_unicas, v_desp_ini, v_desp_fim;
end;
$function$;
