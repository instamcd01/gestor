-- 99Food: valor a receber = repasse real informado pela 99 (09/12/2026).
-- Causa: o robô "Financeiro Sync (99Food)" grava valor_bruto_marketplace = orderAmount, que JÁ É líquido
-- (preço real - comissão + subsídio da 99), e o gatilho recalculava valor_liquido_recebido descontando a comissão
-- e somando o subsídio DE NOVO. Ex.: pedido 1990 repasse 38,36 → gravava 35,35; 7943 repasse 65,42 → 70,94.
-- Conferido com o depósito de 09/12: 38,36 + 65,42 = 103,78.
-- Correção: quando o extrato da 99 (metadata.bill_99food) existe, ele manda: líquido = settlementAmount e
-- bruto = commissionBaseAmount (preço cheio sobre o qual a 99 cobra comissão). O lucro não muda (usa taxa_comissao).
create or replace function public.calcular_comissao_marketplace()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
declare
  v_ped record;
  v_offline boolean;
  v_taxa record;
  v_tem_taxa boolean;
  v_valor_itens numeric;
  v_base_comissao numeric;
  v_promo numeric;
  v_comissao_real numeric;
  v_taxa_cliente numeric := 0;
  v_frete_plat numeric := 0;
  v_bill jsonb;
begin
  select empresa_id, coalesce((metadata->>'pagamentoNaEntrega')::boolean, false) offline,
         valor_total, valor_produtos, valor_entrega, desconto
    into v_ped from pedidos where id = new.pedido_id;
  v_offline := coalesce(v_ped.offline, false);

  select percentual_comissao, taxa_fixa, taxa_gateway into v_taxa
    from marketplace_taxas
   where marketplace_id = new.marketplace_id and empresa_id = v_ped.empresa_id
     and vigencia_inicio <= current_date and (vigencia_fim is null or vigencia_fim >= current_date)
   order by vigencia_inicio desc limit 1;
  v_tem_taxa := found;

  begin
    v_comissao_real := nullif((new.metadata->'price_raw'->>'commission_price')::numeric, 0) / 100;
  exception when others then v_comissao_real := null;
  end;

  if (v_tem_taxa or v_comissao_real is not null) and not coalesce(new.metadata ? 'repasseReal', false) then
    v_base_comissao := coalesce(new.valor_bruto_marketplace, 0);

    if new.marketplace_id = 'd4811153-e210-47b0-b910-ee0440914f60' then
      select coalesce(sum(quantidade * preco_unitario), 0) into v_valor_itens from itens_pedido where pedido_id = new.pedido_id;
      if v_valor_itens > 0 then
        v_base_comissao := v_valor_itens + coalesce(new.taxa_entrega_paga, 0);
      end if;
    end if;

    v_taxa_cliente := least(coalesce(new.taxa_servico_cliente,0), greatest(0, coalesce(v_ped.valor_total,0)
                       - (coalesce(v_ped.valor_produtos,0) + coalesce(v_ped.valor_entrega,0) - coalesce(v_ped.desconto,0))));
    if new.entregador_tipo is not null and new.entregador_tipo <> 'MERCHANT' then
      v_frete_plat := coalesce(v_ped.valor_entrega,0);
    end if;

    v_promo := coalesce(new.incentivo_promocional_ifood, 0) + coalesce(new.incentivo_promocional_external, 0);
    new.taxa_comissao := coalesce(v_comissao_real,
                           v_base_comissao * coalesce(v_taxa.percentual_comissao,0) / 100 + coalesce(v_taxa.taxa_fixa,0));
    new.taxa_gateway := case when v_offline then 0 else v_base_comissao * coalesce(v_taxa.taxa_gateway,0) / 100 end;
    new.outras_taxas := coalesce(new.outras_taxas, 0);
    new.valor_liquido_recebido := case when v_offline then 0
                                       else coalesce(new.valor_bruto_marketplace,0) - v_taxa_cliente - v_frete_plat end
                                  - new.taxa_comissao - new.taxa_gateway - new.outras_taxas + v_promo;
  end if;

  -- 99Food com extrato financeiro: o repasse informado pela 99 é a verdade.
  if new.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' and jsonb_typeof(new.metadata->'bill_99food') = 'object' then
    v_bill := new.metadata->'bill_99food';
    if (v_bill->>'settlementAmount') is not null then
      new.valor_liquido_recebido := (v_bill->>'settlementAmount')::numeric / 100;
    end if;
    if coalesce((v_bill->>'commissionBaseAmount')::numeric, 0) > 0 then
      new.valor_bruto_marketplace := (v_bill->>'commissionBaseAmount')::numeric / 100;
    end if;
  end if;
  return new;
end;
$function$;

-- Reprocessa os pedidos 99 que já têm extrato (o gatilho roda no update de metadata).
update public.marketplace_pedidos set metadata = metadata
 where marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' and metadata ? 'bill_99food';
