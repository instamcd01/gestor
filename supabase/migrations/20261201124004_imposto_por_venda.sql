
alter table empresas
  add column if not exists imposto_venda_percentual numeric(5,2) check (imposto_venda_percentual is null or imposto_venda_percentual between 0 and 50),
  add column if not exists imposto_venda_inicio date;
comment on column empresas.imposto_venda_percentual is 'Alíquota efetiva do imposto sobre cada venda (ex.: DAS do Simples), em %. Descontada do lucro de cada pedido criado a partir de imposto_venda_inicio. Não lançar o DAS do mês como despesa (seria contado 2x).';
alter table pedidos add column if not exists imposto_valor numeric(12,2);
comment on column pedidos.imposto_valor is 'Imposto estimado sobre a venda (empresas.imposto_venda_percentual × receita da loja no pedido). Null quando a loja não configurou.';

create or replace function public.imposto_venda_percentual_vigente(p_empresa_id uuid, p_criado_em timestamptz)
returns numeric language sql stable set search_path to 'public' as $$
  select case when e.imposto_venda_percentual is not null
               and (e.imposto_venda_inicio is null
                    or (coalesce(p_criado_em, now()) at time zone 'America/Sao_Paulo')::date >= e.imposto_venda_inicio)
              then e.imposto_venda_percentual end
  from empresas e where e.id = p_empresa_id;
$$;

-- Estimativa no pedido em aberto (base = valor_total). Ao finalizar,
-- calcular_lucro_pedido refaz com a base certa (sem frete/taxa da plataforma).
create or replace function public.calcular_imposto_venda_pedido()
returns trigger language plpgsql set search_path to 'public' as $$
declare v_pct numeric;
begin
  v_pct := imposto_venda_percentual_vigente(new.empresa_id, new.created_at);
  new.imposto_valor := case when v_pct is null then null
                            else round(greatest(coalesce(new.valor_total,0),0) * v_pct / 100, 2) end;
  return new;
end $$;

drop trigger if exists trg_calcular_imposto_venda on pedidos;
create trigger trg_calcular_imposto_venda before insert or update of valor_total on pedidos
  for each row execute function calcular_imposto_venda_pedido();

CREATE OR REPLACE FUNCTION public.calcular_lucro_pedido()
 RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
declare
  v_custo_itens numeric := 0;
  v_total_taxas_marketplace numeric := 0;
  v_reembolso_promocional numeric := 0;
  v_custos_operacionais numeric := 0;
  v_taxa_mp numeric := 0;
  v_lucro numeric := 0;
  v_receita numeric := 0;
  v_entregador text;
  v_taxa_serv numeric := 0;
  v_taxa_cliente numeric := 0;
  v_frete_plat numeric := 0;
  v_pct_imposto numeric;
begin
  select coalesce(sum(quantidade * custo_unitario),0) into v_custo_itens from itens_pedido where pedido_id = new.id;
  new.custo_total := v_custo_itens;

  if new.marketplace_id is not null then
    select coalesce(taxa_comissao,0) + coalesce(taxa_gateway,0) + coalesce(outras_taxas,0),
           coalesce(incentivo_promocional_ifood,0) + coalesce(incentivo_promocional_external,0),
           entregador_tipo, coalesce(taxa_servico_cliente,0)
      into v_total_taxas_marketplace, v_reembolso_promocional, v_entregador, v_taxa_serv
      from marketplace_pedidos where pedido_id = new.id;

    v_taxa_cliente := least(coalesce(v_taxa_serv,0), greatest(0, coalesce(new.valor_total,0)
                       - (coalesce(new.valor_produtos,0) + coalesce(new.valor_entrega,0) - coalesce(new.desconto,0))));

    if v_entregador is not null and v_entregador <> 'MERCHANT' then
      new.custo_entrega_valor := 0;
      v_frete_plat := coalesce(new.valor_entrega,0);
    end if;
  end if;

  v_custos_operacionais := coalesce(new.custo_embalagem_valor,0) + coalesce(new.taxa_maquininha_valor,0) + coalesce(new.custo_entrega_valor,0);
  v_taxa_mp := coalesce((new.metadata->>'mercadoPagoTaxa')::numeric, 0);

  v_receita := new.valor_total - v_taxa_cliente - v_frete_plat + coalesce(v_reembolso_promocional,0);

  -- Imposto sobre a venda (DAS do Simples etc.), sobre a receita da loja no pedido.
  v_pct_imposto := imposto_venda_percentual_vigente(new.empresa_id, new.created_at);
  new.imposto_valor := case when v_pct_imposto is null then null
                            else round(greatest(v_receita,0) * v_pct_imposto / 100, 2) end;

  v_lucro := new.valor_total - v_taxa_cliente - v_frete_plat - v_custo_itens - v_total_taxas_marketplace
             - v_custos_operacionais - v_taxa_mp + coalesce(v_reembolso_promocional,0)
             - coalesce(new.imposto_valor,0);
  new.lucro_bruto := v_lucro;

  if v_receita > 0 then
    new.margem_percentual := greatest(-9999.99, least(9999.99, round((v_lucro / v_receita) * 100, 2)));
  end if;

  if new.marketplace_id is not null then
    update marketplace_pedidos set lucro_real_canal = v_lucro, margem_real_canal = new.margem_percentual
     where pedido_id = new.id;
  end if;
  return new;
end;
$function$;

drop function if exists public.obter_resumo_custos_operacao(uuid, date, date);
CREATE FUNCTION public.obter_resumo_custos_operacao(p_empresa_id uuid, p_data_inicio date, p_data_fim date)
 RETURNS TABLE(faturamento numeric, lucro_bruto numeric, custo_embalagem numeric, custo_maquininha numeric, custo_entrega numeric, custo_comissao_marketplace numeric, total_despesas_fixas numeric, lucro_liquido_real numeric, custo_imposto numeric)
 LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
declare
  v_faturamento numeric; v_lucro_bruto numeric; v_embalagem numeric; v_maquininha numeric;
  v_entrega numeric; v_comissao numeric; v_despesas numeric; v_imposto numeric;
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
      coalesce(p.imposto_valor, 0) as v_imposto,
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
          - v_imposto
          - (case when v_marketplace_id is not null then v_taxa_comissao + v_taxa_gateway else 0 end)
          + (case when v_marketplace_id is not null then v_reembolso_promocao else 0 end)
      end
    ), 0),
    coalesce(sum(v_custo_embalagem), 0),
    coalesce(sum(v_custo_maquininha), 0),
    coalesce(sum(v_custo_entrega), 0),
    coalesce(sum(v_imposto), 0)
  into v_faturamento, v_lucro_bruto, v_embalagem, v_maquininha, v_entrega, v_imposto
  from base;

  select coalesce(sum(mp.taxa_comissao), 0) into v_comissao
  from marketplace_pedidos mp join pedidos p on p.id = mp.pedido_id
  where p.empresa_id = p_empresa_id and p.status not in ('cancelado')
    and p.created_at::date between p_data_inicio and p_data_fim;

  -- Custo diluído (diluir_meses > 1) entra só a parcela de cada mês de uso.
  select coalesce(sum(despesa_custo_no_periodo(d.valor, d.data_vencimento, d.diluir_meses, d.diluir_inicio,
                                                p_data_inicio, p_data_fim)), 0)
  into v_despesas
  from despesas d
  where d.empresa_id = p_empresa_id
    and d.status <> 'cancelado'
    and d.deleted_at is null
    and (d.data_vencimento between p_data_inicio and p_data_fim or coalesce(d.diluir_meses, 1) > 1)
    -- Mercadoria pra revenda vira custo quando é vendida (lucro do pedido);
    -- o DAS do mês já sai pedido a pedido (imposto_valor) — não contar 2x.
    and coalesce(d.categoria, '') not in ('Fornecedores', 'Mercadoria para revenda', 'Imposto do mês (DAS)');

  return query select v_faturamento, v_lucro_bruto, v_embalagem, v_maquininha, v_entrega,
    v_comissao, v_despesas, v_lucro_bruto - v_despesas, v_imposto;
end;
$function$;
grant execute on function public.obter_resumo_custos_operacao(uuid, date, date) to authenticated;
