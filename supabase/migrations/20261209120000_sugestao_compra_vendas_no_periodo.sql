-- Sugestão de compra: quantidade VENDIDA no período analisado (09/12, pedido do Lucas).
-- Pra conferir item a item que a sugestão não ficou abaixo do que de fato saiu
-- (ex.: pouco estoque, sugestão 0, mas vendeu no período). Mesma contagem da
-- demanda: pedidos 'entregue' de todos os canais; venda de fracionado (granel,
-- comprimido avulso) conta no produto fechado, dividida pelo fator. pedidos_periodo =
-- em quantos pedidos (10 un num pedido só ≠ 10 pedidos de 1 un).
-- Muda o tipo de retorno → DROP + CREATE (o app antigo ignora a coluna nova).

DROP FUNCTION IF EXISTS public.sugestoes_pedido_compra_v2(uuid, integer, integer);

CREATE FUNCTION public.sugestoes_pedido_compra_v2(p_empresa_id uuid, p_dias_analise integer DEFAULT 30, p_dias_cobertura integer DEFAULT 30)
 RETURNS TABLE(produto_id uuid, produto_nome text, fornecedor_id uuid, fornecedor_nome text, prazo_entrega_dias integer, estoque_atual integer, venda_media_diaria numeric, quantidade_sugerida integer, custo_unitario numeric, classe_abc text, classe_xyz text, fornecedor_escolhido boolean, prazo_origem text, dias_sem_estoque integer, quantidade_a_caminho integer, estoque_minimo_cadastrado integer, estoque_minimo_efetivo integer, em_observacao boolean, vendas_12_meses integer, ultima_venda date, vendas_3_meses integer, dias_com_estoque_3_meses integer, vendas_periodo numeric, pedidos_periodo integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  -- Demanda e observação: _demanda_compra_produtos (mesma conta do ajuste
  -- mensal do mínimo). Mínimo: fixado pelo usuário vale como está; senão é
  -- teto, limitado a ~60 dias de venda. Em observação e não fixado → sugestão 0.
  WITH demanda AS (SELECT * FROM _demanda_compra_produtos(p_dias_analise)),
  vendas_periodo AS (
    SELECT COALESCE(pr.fracionado_de_id, ip.produto_id) AS produto_id,
           ROUND(SUM(ip.quantidade::numeric / CASE WHEN pr.fracionado_de_id IS NOT NULL
             THEN GREATEST(COALESCE(pr.fator_fracionamento, 1), 1) ELSE 1 END), 1) AS qtd,
           COUNT(DISTINCT pe.id)::integer AS pedidos
    FROM itens_pedido ip JOIN pedidos pe ON pe.id = ip.pedido_id
    JOIN produtos pr ON pr.id = ip.produto_id
    WHERE pe.empresa_id = get_empresa_id() AND pe.status = 'entregue'
      AND pe.created_at >= now() - make_interval(days => p_dias_analise)
    GROUP BY 1
  ),
  estoque_produto AS (
    SELECT e.produto_id, SUM(e.quantidade_atual - COALESCE(e.quantidade_reservada, 0))::integer AS disponivel,
           SUM(COALESCE(e.quantidade_minima, 0))::integer AS minima, bool_or(e.minimo_fixado) AS fixado
    FROM estoque e WHERE e.empresa_id = get_empresa_id() GROUP BY e.produto_id
  ),
  minimo AS (
    SELECT d.produto_id,
      CASE WHEN COALESCE(ep.fixado, false) THEN COALESCE(ep.minima, 0)
           WHEN d.em_observacao THEN 0
           ELSE LEAST(COALESCE(ep.minima, 0), GREATEST(1, CEIL(d.venda_media_diaria * 60)))::integer
      END AS efetivo,
      (d.em_observacao AND NOT COALESCE(ep.fixado, false)) AS zera
    FROM demanda d LEFT JOIN estoque_produto ep ON ep.produto_id = d.produto_id
  ),
  a_caminho AS (
    SELECT COALESCE(i.produto_substituto_id, i.produto_id) AS produto_id,
           SUM(GREATEST(COALESCE(i.quantidade_confirmada, i.quantidade_pedida) - COALESCE(i.quantidade_recebida, 0), 0))::integer AS qtd
    FROM itens_pedido_compra i
    JOIN pedidos_compra pc ON pc.id = i.pedido_compra_id
    WHERE pc.empresa_id = get_empresa_id()
      AND pc.status IN ('enviado', 'confirmado')
      AND COALESCE(pc.data_envio, pc.data_confirmacao, pc.created_at) >= now() - interval '20 days'
    GROUP BY 1
  ),
  classificacao AS (SELECT mx.produto_id, mx.classe_abc, mx.classe_xyz FROM matriz_abc_xyz(p_empresa_id) mx),
  prazo AS (SELECT * FROM prazo_entrega_efetivo_fornecedores()),
  vinculos_ativos AS (
    SELECT pf.id AS produto_fornecedor_id, pf.produto_id, pf.fornecedor_id, pf.custo_unitario, pf.principal
    FROM produto_fornecedores pf WHERE pf.empresa_id = get_empresa_id() AND pf.ativo = true
  ),
  escolha AS (
    SELECT DISTINCT ON (produto_id) produto_id, produto_fornecedor_id AS escolhido_id, custo_unitario AS custo_escolhido
    FROM vinculos_ativos ORDER BY produto_id, principal DESC, custo_unitario ASC
  ),
  quantidade_por_produto AS (
    SELECT e.produto_id,
      CASE WHEN COALESCE(mn.zera, false) THEN 0 ELSE
      GREATEST(GREATEST(
        CEIL(COALESCE(d.venda_media_diaria, 0) * GREATEST(COALESCE(pz.prazo, 0),
          p_dias_cobertura * CASE COALESCE(c.classe_xyz, 'sem_dado') WHEN 'Z' THEN 1.6 WHEN 'Y' THEN 1.3 ELSE 1.0 END
        ) - COALESCE(ep.disponivel, 0) - COALESCE(ac.qtd, 0)),
        COALESCE(mn.efetivo, 0) - COALESCE(ep.disponivel, 0) - COALESCE(ac.qtd, 0)), 0)
      END::integer AS quantidade_sugerida
    FROM escolha e
    JOIN vinculos_ativos va ON va.produto_fornecedor_id = e.escolhido_id
    LEFT JOIN prazo pz ON pz.fornecedor_id = va.fornecedor_id
    LEFT JOIN demanda d ON d.produto_id = e.produto_id
    LEFT JOIN minimo mn ON mn.produto_id = e.produto_id
    LEFT JOIN estoque_produto ep ON ep.produto_id = e.produto_id
    LEFT JOIN a_caminho ac ON ac.produto_id = e.produto_id
    LEFT JOIN classificacao c ON c.produto_id = e.produto_id
  )
  SELECT p.id, p.nome, f.id, f.nome, pz.prazo, COALESCE(ep.disponivel, 0), COALESCE(d.venda_media_diaria, 0),
    qpp.quantidade_sugerida,
    COALESCE((SELECT fd.custo_unitario FROM faixas_desconto_produto_fornecedor fd
      WHERE fd.produto_fornecedor_id = va.produto_fornecedor_id AND fd.quantidade_minima <= qpp.quantidade_sugerida
      ORDER BY fd.quantidade_minima DESC LIMIT 1), va.custo_unitario),
    COALESCE(c.classe_abc, 'sem_dado'), COALESCE(c.classe_xyz, 'sem_dado'),
    (va.produto_fornecedor_id = e.escolhido_id), pz.origem, COALESCE(d.dias_sem_estoque, 0), COALESCE(ac.qtd, 0),
    COALESCE(ep.minima, 0), COALESCE(mn.efetivo, 0), COALESCE(mn.zera, false),
    COALESCE(d.vendas_12_meses, 0), d.ultima_venda,
    COALESCE(d.vendas_3_meses, 0), COALESCE(d.dias_com_estoque_3_meses, 0),
    COALESCE(vp.qtd, 0), COALESCE(vp.pedidos, 0)
  FROM vinculos_ativos va
  JOIN escolha e ON e.produto_id = va.produto_id
  JOIN quantidade_por_produto qpp ON qpp.produto_id = va.produto_id
  JOIN produtos p ON p.id = va.produto_id
  JOIN fornecedores f ON f.id = va.fornecedor_id
  LEFT JOIN prazo pz ON pz.fornecedor_id = f.id
  LEFT JOIN demanda d ON d.produto_id = p.id
  LEFT JOIN minimo mn ON mn.produto_id = p.id
  LEFT JOIN estoque_produto ep ON ep.produto_id = p.id
  LEFT JOIN a_caminho ac ON ac.produto_id = p.id
  LEFT JOIN classificacao c ON c.produto_id = p.id
  LEFT JOIN vendas_periodo vp ON vp.produto_id = p.id
  WHERE p.empresa_id = get_empresa_id() AND p.ativo = true AND p.deleted_at IS NULL
    AND p.fracionado_de_id IS NULL
    AND NOT p.nao_sugerir_compra
    AND (p.sugestao_compra_pausada_ate IS NULL OR p.sugestao_compra_pausada_ate <= current_date)
    AND (va.produto_fornecedor_id = e.escolhido_id OR COALESCE(c.classe_abc, 'sem_dado') IN ('A', 'B')
         OR va.custo_unitario <= e.custo_escolhido * 0.9)
  ORDER BY f.nome, qpp.quantidade_sugerida DESC, p.nome, (va.produto_fornecedor_id = e.escolhido_id) DESC;
$function$;

REVOKE ALL ON FUNCTION public.sugestoes_pedido_compra_v2(uuid, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sugestoes_pedido_compra_v2(uuid, integer, integer) TO authenticated, service_role;
