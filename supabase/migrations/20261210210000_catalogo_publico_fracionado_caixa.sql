-- View pública do catálogo ganha fracionado_de_id, fator_fracionamento e apresentacao
-- (site mostra 'Caixa com N' ao lado dos sabores; já aplicada em produção via MCP em 10/12).
CREATE OR REPLACE VIEW catalogo_produtos_publico AS

 SELECT p.id,
    p.empresa_id,
    p.nome,
    p.descricao,
    p.categoria,
    p.subcategoria,
    p.marca,
    p.preco,
    p.preco_promocional,
    COALESCE(p.imagem_url, img.imagem_url) AS imagem_url,
    p.unidade_medida,
    p.permite_fracionamento,
    p.destaque,
    p.produto_pai_id,
    COALESCE(p.imagem_url_secundaria, img.imagem_url_secundaria) AS imagem_url_secundaria,
    texto_busca_produto(p.nome::text, p.marca::text, p.fabricante::text) AS nome_busca,
    p.tipo_variacao,
    p.variante_label,
    p.fabricante,
    p.especie,
    p.fase,
    p.porte,
        CASE
            WHEN p.eh_kit THEN estoque_disponivel_kit(p.id)
            ELSE COALESCE(( SELECT sum(est.quantidade_atual) AS sum
               FROM estoque est
              WHERE est.produto_id = p.id), 0::bigint)::integer
        END AS estoque_disponivel,
    p.eh_kit,
        CASE
            WHEN p.eh_kit THEN ( SELECT sum(cp.preco * kc.quantidade::numeric) AS sum
               FROM kit_componentes kc
                 JOIN produtos cp ON cp.id = kc.componente_produto_id
              WHERE kc.kit_id = p.id)
            ELSE NULL::numeric
        END AS preco_cheio_kit,
    ( SELECT max(pc.preco) AS max
           FROM produto_canal pc
          WHERE pc.produto_id = p.id AND pc.disponivel = true) AS preco_ancora_canais,
    p.peso,
    p.updated_at,
    p.dose,
    row_number() OVER (PARTITION BY (COALESCE(p.produto_pai_id, p.id)) ORDER BY (p.produto_pai_id IS NULL) DESC, p.peso, p.nome) = 1 AS e_representante_familia,
    p.codigo_barras::text AS codigo_barras,
    p.imagem_atualizada_em,
    unaccent(lower(replace(COALESCE(p.fabricante, ''::character varying)::text, ' '::text, ''::text))) AS fabricante_busca,
    p.fracionado_de_id,
    p.fator_fracionamento,
    p.apresentacao
   FROM produtos p
     JOIN empresas e ON e.id = p.empresa_id
     LEFT JOIN catalogo_imagens_barcode img ON img.codigo_barras = p.codigo_barras::text AND p.codigo_barras IS NOT NULL AND p.codigo_barras::text <> ''::text
  WHERE p.ativo = true AND p.exibir_no_catalogo = true AND e.catalogo_ativo = true AND
        CASE
            WHEN p.eh_kit THEN estoque_disponivel_kit(p.id)
            ELSE COALESCE(( SELECT sum(est.quantidade_atual) AS sum
               FROM estoque est
              WHERE est.produto_id = p.id), 0::bigint)::integer
        END > 0;
