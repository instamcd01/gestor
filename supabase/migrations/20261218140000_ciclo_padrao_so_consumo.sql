-- Recompra (decisão do Lucas, 18/12): o ciclo padrão da loja (30 dias) vale só pra produto de
-- consumo (ração, sachê, alimento terapêutico, areia, antipulgas, vermífugo, tapete). Produto de
-- outra categoria sem ciclo próprio fica fora da recompra até alguém dar um ciclo pra ele — antes,
-- panetone, bandeja, remédio de tratamento etc. caíam nos 30 dias e entravam nas campanhas.
create or replace function public._ciclo_padrao_se_consumo(p_categoria text, p_padrao integer)
 returns integer
 language sql
 immutable
as $function$
  select case when p_categoria in ('Ração para Cães', 'Ração para Gatos', 'Sachês para Cães', 'Sachês para Gatos',
                                   'Alimento Terapêutico', 'Areia Sanitária', 'Antipulgas Cães', 'Antipulgas Gatos',
                                   'Vermífugos', 'Tapetes Higiênicos')
              then p_padrao end
$function$;

-- Troca o padrão da loja pela versão "só consumo" nas duas listas de recompra e no contexto do
-- cliente (atendente), sem reescrever o resto das definições.
do $$
declare
  v text;
  d text;
  n text;
begin
  foreach v in array array['v_produtos_prontos_recompra', 'v_produtos_segunda_chance_recompra'] loop
    d := pg_get_viewdef(('public.' || v)::regclass);
    if position('_ciclo_padrao_se_consumo' in d) > 0 then continue; end if;
    n := replace(d, 'e.ciclo_recompra_padrao_dias', 'public._ciclo_padrao_se_consumo(pr.categoria::text, e.ciclo_recompra_padrao_dias)');
    if n = d then raise exception 'padrão não encontrado em %', v; end if;
    execute format('create or replace view public.%I as %s', v, n);
  end loop;

  d := pg_get_functiondef('public.buscar_contexto_cliente'::regproc);
  if position('_ciclo_padrao_se_consumo' in d) = 0 then
    n := replace(d, '(select ciclo_recompra_padrao_dias from empresas where id = p_empresa_id)',
                 'public._ciclo_padrao_se_consumo(pr.categoria::text, (select ciclo_recompra_padrao_dias from empresas where id = p_empresa_id))');
    if n = d then raise exception 'padrão não encontrado em buscar_contexto_cliente'; end if;
    execute n;
  end if;
end $$;
