-- INARI (04/12) — passo 5 do mapa (segurança antes da 1ª loja real).
-- Funções SECURITY DEFINER que qualquer pessoa (até sem login) podia chamar pela API.
-- Conferido: nenhuma é chamada por função comum (invoker) nem por regra de tabela, exceto
-- entrega_oferta_custo_pedidos (chamada por calcular_custos_operacionais_pedido → fica pra quem tem login).
-- O agendador (pg_cron) e o n8n usam o banco direto (postgres), não dependem destas permissões.

-- 1) Só uso interno (agendador, gatilhos, n8n, outras funções definer): fecha pra anon e authenticated.
do $$
declare f text;
begin
  foreach f in array array[
    'public.food99_conciliar_estoque()',
    'public.food99_enviar_cancelamento_parcial(uuid)',
    'public.food99_garantir_reabertura()',
    'public.food99_ler_cancelamento_parcial()',
    'public.food99_verificar_conexao()',
    'public.entrega_oferta_atrasos(uuid)',
    'public.entrega_oferta_cabe(uuid, uuid[], uuid)',
    'public.fiscal_das_pago_em(uuid, date)',
    'public._whatsapp_nao_atender(uuid, text)',
    'public._whatsapp_texto_automatico_app(uuid, text)',
    'public.cliente_abriu_avaliacao_google(uuid, uuid, text)',
    'public.cliente_pediu_avaliacao_google(uuid, uuid, text)',
    'public.repetir_pedido_whatsapp(uuid, uuid, uuid)'
  ] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;

-- 2) Usadas pelo app (com login): fecha só pra quem não tem login.
do $$
declare f text;
begin
  foreach f in array array[
    'public.entrega_oferta_custo_pedidos(uuid)',
    'public.calcular_preco_sugerido(uuid)',
    'public.calcular_custo_por_km_veiculo(uuid, date, date)'
  ] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
