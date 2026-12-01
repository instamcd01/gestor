-- NFC-e: fila, payload pro emissor (inari-fiscal), resultado e emissão automática.
-- (Versão final: inclui a correção de 20261201130957_fiscal_nfce_pegar_fix e a descrição
--  do item pelo nome do produto, aplicada no banco por DO block no mesmo dia.)

-- Cria (ou devolve) a NFC-e do pedido. Uma nota viva por pedido; rejeitada/erro reaproveita o mesmo número.
create or replace function public.fiscal_nfce_enfileirar(p_pedido uuid)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v_ped record; v_cfg record; v_id uuid; v_num record;
begin
  select * into v_ped from pedidos where id = p_pedido;
  if not found or v_ped.status = 'cancelado' then return null; end if;
  select * into v_cfg from fiscal_config where empresa_id = v_ped.empresa_id and ativo;
  if not found then return null; end if;
  select id into v_id from notas_fiscais
   where pedido_id = p_pedido and modelo = 65 and ambiente = v_cfg.ambiente and status not in ('cancelada','inutilizada')
   order by created_at desc limit 1;
  if v_id is not null then return v_id; end if;
  select * into v_num from fiscal_reservar_numero(v_ped.empresa_id, v_cfg.ambiente);
  insert into notas_fiscais (empresa_id, pedido_id, modelo, ambiente, serie, numero, status)
  values (v_ped.empresa_id, p_pedido, 65, v_cfg.ambiente, v_num.serie, v_num.numero, 'fila') returning id into v_id;
  return v_id;
end $$;
revoke all on function public.fiscal_nfce_enfileirar(uuid) from public, anon;
grant execute on function public.fiscal_nfce_enfileirar(uuid) to authenticated;

-- Monta tudo que o emissor precisa (emitente, itens com NCM/CFOP/CSOSN, rateios, pagamentos).
-- Total da nota = receita da loja no pedido: valor_total − taxa de serviço da plataforma − frete da plataforma + incentivo pago pela plataforma.
create or replace function public.fiscal_nfce_payload(p_nota uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare
  v_n record; v_p record; v_c record; v_mp record;
  v_incentivo numeric := 0; v_taxa_cli numeric := 0; v_frete_plat numeric := 0;
  v_prod numeric; v_desc numeric; v_outro numeric; v_total numeric; v_canal text;
  v_itens jsonb; v_pags jsonb; v_tpag text; v_xpag text;
begin
  select * into v_n from notas_fiscais where id = p_nota;
  select * into v_p from pedidos where id = v_n.pedido_id;
  select * into v_c from fiscal_config where empresa_id = v_n.empresa_id;
  select * into v_mp from marketplace_pedidos where pedido_id = v_p.id;
  v_canal := coalesce(v_p.canal_venda, v_p.origem, '');
  if v_mp.id is not null then
    v_incentivo := coalesce(v_mp.incentivo_promocional_ifood,0) + coalesce(v_mp.incentivo_promocional_external,0);
    v_taxa_cli := least(coalesce(v_mp.taxa_servico_cliente,0), greatest(0, v_p.valor_total - (coalesce(v_p.valor_produtos,0) + coalesce(v_p.valor_entrega,0) - coalesce(v_p.desconto,0))));
    if v_mp.entregador_tipo is not null and v_mp.entregador_tipo <> 'MERCHANT' then v_frete_plat := coalesce(v_p.valor_entrega,0); end if;
  end if;

  select coalesce(sum(round(quantidade * preco_unitario, 2)),0), coalesce(sum(coalesce(desconto_item,0)),0)
    into v_prod, v_desc from itens_pedido where pedido_id = v_p.id;
  v_desc := v_desc + greatest(0, coalesce(v_p.desconto,0) - v_incentivo);
  v_total := round(v_p.valor_total - v_taxa_cli - v_frete_plat + v_incentivo, 2);
  v_outro := v_total - (v_prod - v_desc);           -- frete da loja, acréscimo do cartão
  if v_outro < 0 then v_desc := v_desc - v_outro; v_outro := 0; end if;
  if v_prod <= 0 or v_desc >= v_prod then raise exception 'pedido sem valor de produtos para a nota'; end if;

  with it as (
    select i.id, row_number() over (order by i.created_at, i.id) n, count(*) over () qt,
           i.quantidade q, i.preco_unitario vu, round(i.quantidade * i.preco_unitario, 2) vp,
           pr.id prod_id, coalesce(nullif(pr.sku,''), left(replace(pr.id::text,'-',''),12)) cod, pr.codigo_barras ean,
           left(regexp_replace(replace(pr.nome, ' – ', ' - '), '\s+', ' ', 'g'), 120) descr,
           coalesce(pr.ncm, '00000000') ncm, pr.origem_mercadoria orig,
           fiscal_regra_item(pr.ncm, pr.csosn, pr.cfop, pr.cest) regra,
           case when lower(coalesce(pr.unidade_medida,'')) in ('kg','quilo') then 'KG' else 'UN' end un
    from itens_pedido i join produtos pr on pr.id = i.produto_id
    where i.pedido_id = v_p.id
  ), r as (
    select it.*,
      case when n < qt then round(v_desc * vp / v_prod, 2) end d0,
      case when n < qt then round(v_outro * vp / v_prod, 2) end o0
    from it
  ), r2 as (
    select r.*,
      coalesce(d0, v_desc - coalesce(sum(d0) over (), 0)) d,
      coalesce(o0, v_outro - coalesce(sum(o0) over (), 0)) o
    from r
  )
  select jsonb_agg(jsonb_build_object(
      'codigo', cod, 'ean', ean, 'descricao', descr, 'ncm', ncm, 'cest', regra->>'cest',
      'cfop', regra->>'cfop', 'csosn', regra->>'csosn', 'origem', orig, 'unidade', un,
      'quantidade', q, 'valor_unitario', vu, 'valor_produto', vp, 'desconto', d, 'outros', o) order by n)
    into v_itens from r2;

  v_tpag := case
    when v_p.tipo_pagamento ilike 'pix%' then '17'
    when v_p.tipo_pagamento ilike '%crédito%' or v_p.tipo_pagamento ilike '%credito%' then '03'
    when v_p.tipo_pagamento ilike '%débito%' or v_p.tipo_pagamento ilike '%debito%' then '04'
    when v_p.tipo_pagamento ilike 'dinheiro%' then '01'
    else '99' end;
  v_xpag := case when v_tpag = '99' then left(coalesce(nullif(v_p.tipo_pagamento,''), 'Outros'), 60) end;
  v_pags := jsonb_build_array(jsonb_build_object('tpag', v_tpag, 'valor', v_total - v_incentivo, 'xpag', v_xpag));
  if v_incentivo > 0 then
    v_pags := v_pags || jsonb_build_array(jsonb_build_object('tpag', '99', 'valor', v_incentivo, 'xpag', 'Incentivo pago pela plataforma'));
  end if;

  return jsonb_build_object(
    'nota_id', v_n.id, 'empresa_id', v_n.empresa_id, 'pedido_id', v_p.id, 'pedido_numero', v_p.numero_sequencial,
    'modelo', 65, 'ambiente', v_n.ambiente, 'serie', v_n.serie, 'numero', v_n.numero,
    'chave_anterior', v_n.chave,
    'csc_id', case when v_n.ambiente = 1 then v_c.csc_id_producao else v_c.csc_id_homolog end,
    'csc_segredo', case when v_n.ambiente = 1 then v_c.csc_segredo_producao else v_c.csc_segredo_homolog end,
    'emitente', jsonb_build_object('cnpj', v_c.cnpj, 'ie', v_c.ie, 'crt', v_c.crt, 'razao_social', v_c.razao_social,
        'nome_fantasia', v_c.nome_fantasia, 'logradouro', v_c.logradouro, 'numero', v_c.numero, 'complemento', v_c.complemento,
        'bairro', v_c.bairro, 'cod_municipio', v_c.cod_municipio, 'municipio', v_c.municipio, 'uf', v_c.uf, 'cep', v_c.cep, 'telefone', v_c.telefone),
    'ind_pres', case when v_canal = 'loja_fisica' and coalesce(v_p.valor_entrega,0) = 0 then 1 else 4 end,
    'intermediador', case when v_canal = 'ifood' then jsonb_build_object('cnpj', '14380200000121', 'id', coalesce(v_c.nome_fantasia, 'loja')) end,
    'itens', v_itens,
    'totais', jsonb_build_object('produtos', v_prod, 'desconto', v_desc, 'outros', v_outro, 'total', v_total),
    'pagamentos', v_pags,
    'info', 'Pedido #' || v_p.numero_sequencial || coalesce(' (' || v_canal || ')', ''));
end $$;
revoke all on function public.fiscal_nfce_payload(uuid) from public, anon, authenticated;

-- Emissor pega as notas da fila (trava por linha: dois processos nunca enviam a mesma).
create or replace function public.fiscal_nfce_pegar(p_limite int default 5)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_ids uuid[]; v_out jsonb := '[]'::jsonb; v_id uuid;
begin
  with c as (
    select id from notas_fiscais
     where (status = 'fila' or (status = 'erro' and tentativas < 5 and updated_at < now() - interval '2 minutes')
            or (status = 'enviando' and updated_at < now() - interval '5 minutes'))
     order by created_at limit p_limite for update skip locked),
  u as (update notas_fiscais n set status = 'enviando', tentativas = n.tentativas + 1, updated_at = now()
          from c where n.id = c.id returning n.id)
  select array_agg(id) into v_ids from u;
  foreach v_id in array coalesce(v_ids, '{}') loop
    begin
      v_out := v_out || jsonb_build_array(fiscal_nfce_payload(v_id));
    exception when others then
      update notas_fiscais set status = 'erro', motivo = left(sqlerrm, 300), updated_at = now() where id = v_id;
    end;
  end loop;
  return v_out;
end $$;
revoke all on function public.fiscal_nfce_pegar(int) from public, anon, authenticated;

-- Emissor devolve o resultado.
create or replace function public.fiscal_nfce_resultado(p_nota uuid, p_status text, p_cstat text, p_motivo text,
  p_chave text default null, p_protocolo text default null, p_xml text default null, p_qrcode text default null)
returns void language sql security definer set search_path to 'public' as $$
  update notas_fiscais set status = p_status, cstat = p_cstat, motivo = left(p_motivo, 500),
    chave = coalesce(p_chave, chave), protocolo = coalesce(p_protocolo, protocolo), xml = coalesce(p_xml, xml),
    qrcode_url = coalesce(p_qrcode, qrcode_url),
    emitida_em = case when p_status = 'autorizada' then now() else emitida_em end, updated_at = now()
  where id = p_nota;
$$;
revoke all on function public.fiscal_nfce_resultado(uuid, text, text, text, text, text, text, text) from public, anon, authenticated;

-- Emissão automática: quando o pedido sai pra entrega ou é entregue (balcão), entra na fila.
create or replace function public.trg_fiscal_nfce_pedido()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.status in ('saiu_para_entrega','entregue') and old.status is distinct from new.status
     and old.status not in ('saiu_para_entrega','entregue')
     and exists (select 1 from fiscal_config c where c.empresa_id = new.empresa_id and c.ativo and c.emitir_automatico)
     and new.created_at > now() - interval '2 days' then
    perform fiscal_nfce_enfileirar(new.id);
  end if;
  return new;
end $$;
drop trigger if exists trg_fiscal_nfce on public.pedidos;
create trigger trg_fiscal_nfce after update of status on public.pedidos for each row execute function trg_fiscal_nfce_pedido();
