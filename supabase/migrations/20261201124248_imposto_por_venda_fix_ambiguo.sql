do $$
declare d text;
begin
  d := pg_get_functiondef('public.obter_resumo_custos_operacao'::regproc);
  d := replace(d, 'coalesce(p.imposto_valor, 0) as v_imposto,', 'coalesce(p.imposto_valor, 0) as v_imposto_pedido,');
  d := replace(d, '- v_custo_maquininha - v_taxa_mp
          - v_imposto
', '- v_custo_maquininha - v_taxa_mp
          - v_imposto_pedido
');
  d := replace(d, 'coalesce(sum(v_imposto), 0)', 'coalesce(sum(v_imposto_pedido), 0)');
  execute d;
end $$;
