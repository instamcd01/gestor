-- Auditoria 15/12
-- 1) "Chegou certinho" tocado 2x no mesmo segundo (Iris, 14/12): as duas execuções passavam pela checagem
--    "já respondido" antes de gravar → resposta e "favorzinho" em dobro. Trava por pedido na transação.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.pedido_resposta_entregue'::regproc);
  n := replace(d,
    $a$  -- Toque repetido no mesmo botão não gera outra resposta.$a$,
    $b$  -- 15/12: 2 toques no mesmo segundo — o 2º espera o 1º gravar o evento e cai no "já respondido".
  perform pg_advisory_xact_lock(hashtext('pedido_entregue_resposta:' || v_pedido_id::text));
  -- Toque repetido no mesmo botão não gera outra resposta.$b$);
  if n = d then raise exception 'ponto de inserção não encontrado em pedido_resposta_entregue'; end if;
  execute n;
end $mig$;

-- 2) Convite "ração de graça" (mesma imagem, mesmo código) ia a cada pedido entregue: Iris recebeu
--    em 13/12 e 14/12. Mínimo entre convites pro mesmo cliente: 12 h → 7 dias.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.campanhas_pendentes_envio_automatico'::regproc);
  n := replace(d,
    $a$where ci.cliente_id = cl.id and ci.enviado_em > now() - interval '12 hours')$a$,
    $b$where ci.cliente_id = cl.id and ci.enviado_em > now() - interval '7 days')$b$);
  if n = d then raise exception 'trava de 12 h não encontrada em campanhas_pendentes_envio_automatico'; end if;
  execute n;
end $mig$;
