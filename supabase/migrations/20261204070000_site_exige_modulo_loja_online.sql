-- Site da loja só funciona com o módulo Loja Online instalado (INARI, 04/12; antes qualquer loja
-- ligava o catálogo e vendia, mesmo em plano sem site). DP tem o módulo: sem mudança.
-- Testado: sem o módulo o pedido do site é recusado e o catálogo some (DP e Pet Teste E2E seguem na view).

create or replace function public.pedido_site_exige_modulo()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if NEW.canal_venda = 'site_proprio' and not public.modulo_ativo(NEW.empresa_id, 'loja_online') then
    raise exception 'O site desta loja não está ativo (módulo Loja Online não instalado).';
  end if;
  return NEW;
end;
$$;
drop trigger if exists trg_pedido_site_exige_modulo on public.pedidos;
create trigger trg_pedido_site_exige_modulo before insert on public.pedidos
  for each row execute function public.pedido_site_exige_modulo();

-- catalogo_empresas_publico: mesma definição da 20261204060000 + filtro do módulo.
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
  WHERE catalogo_ativo = true AND catalogo_slug IS NOT NULL
    AND public.modulo_ativo(id, 'loja_online');
