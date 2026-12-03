-- Ícone do app/site por loja (INARI, 04/12). Antes todo site usava os ícones da Delivery Pet
-- (aba do navegador, tela inicial do iPhone/Android, tela de abertura do iPhone).
-- null = o site gera um ícone com a inicial da loja (ou a logo) na hora (gestor-loja, rota /loja/<slug>/icone-app/<tamanho>.png).
alter table public.empresas add column if not exists app_icones jsonb;
comment on column public.empresas.app_icones is
  'Ícones do site instalável da loja: {"192","512","apple","favicon","fundo","splash":bool}. null = gerado pelo site (inicial/logo da loja).';

-- DP continua com os arquivos de hoje (nada muda pra ela).
update public.empresas
   set app_icones = jsonb_build_object(
     '192', '/app-icons/icon-192-v2.png',
     '512', '/app-icons/icon-512-v2.png',
     'apple', '/app-icons/dp-apple-180.png',
     'favicon', '/app-icons/dp-icon-512.png',
     'ico', '/favicon.ico',
     'fundo', '#2DA6E2',
     'splash', true)
 where id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4';

-- catalogo_empresas_publico ganha app_icones no fim (mesma definição de antes + a coluna).
create or replace view public.catalogo_empresas_publico as
 SELECT id, nome, catalogo_slug, catalogo_modelo, cor_primaria, cor_secundaria, logo_url, tema_preferido,
    whatsapp_catalogo, instagram, facebook, catalogo_info_extra, valor_minimo_pedido, metodos_pagamento_ativos,
    horario_funcionamento, aceita_pedidos_online,
        CASE WHEN aceita_retirada THEN endereco ELSE NULL::text END AS endereco,
    cidade, estado,
        CASE WHEN aceita_retirada THEN cep ELSE NULL::character varying END::character varying(20) AS cep,
    chave_pix, aceita_retirada, mostrar_estoque_baixo, bandeiras_aceitas, taxas_parcelamento, valor_minimo_parcela,
    retirada_prazo_min, taxa_servico_tipo, taxa_servico_valor, pagamento_online_disponibilidade, mp_pix_ativo,
    mp_debito_ativo, petcash_ativo, petcash_percentual, petcash_validade_dias, petcash_uso_maximo_percentual,
    petcash_pedido_minimo_uso, preco_ancora_marketplace_ativo, ga4_measurement_id,
    ( SELECT jsonb_build_object('motivo', p.motivo, 'fim', p.fim) AS jsonb_build_object
           FROM pausas_loja p
          WHERE p.empresa_id = empresas.id AND (p.canais IS NULL OR ('proprios'::text = ANY (p.canais))) AND p.status = 'ativa'::text
          ORDER BY p.fim DESC
         LIMIT 1) AS pausa_ativa,
    ( SELECT jsonb_agg(jsonb_build_object('inicio', p.inicio, 'fim', p.fim) ORDER BY p.inicio) AS jsonb_agg
           FROM pausas_loja p
          WHERE p.empresa_id = empresas.id AND (p.canais IS NULL OR ('proprios'::text = ANY (p.canais))) AND (p.status = ANY (ARRAY['agendada'::text, 'ativa'::text])) AND p.fim > now() AND p.inicio < (now() + '7 days'::interval)) AS pausas_agendamento,
    seo_titulo, seo_descricao, seo_regiao, seo_bairros, perfis_externos, indicacao_ativo, indicacao_valor_amigo,
    indicacao_valor_indicador, indicacao_pedido_minimo, indicacao_limite_mes,
    app_icones
   FROM empresas
  WHERE catalogo_ativo = true AND catalogo_slug IS NOT NULL;
