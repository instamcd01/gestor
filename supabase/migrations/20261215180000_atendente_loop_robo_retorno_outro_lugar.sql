-- Auditoria 15/12 (conversas 12–14/12)
-- 1) "Conseguiu ver?" ia pra quem já tinha dito "estou comprando em outro lugar" (Carine, 12/12).
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_retorno_candidatos'::regproc);
  n := replace(d, $a$deixa pra|desist)$a$,
    $b$deixa pra|desist|outro lugar|outra loja|comprando em|j[aá] comprei|pedir pelo app|vou pedir pelo|n[aã]o precis)$b$);
  if n = d then raise exception 'regex de despedida não encontrada em whatsapp_retorno_candidatos'; end if;
  execute n;
end $mig$;

-- 2) Robô de outra empresa respondendo "Por favor, digite uma resposta válida." em loop: a atendente
--    respondeu 5 vezes (14/12). Mesma mensagem do cliente 3x seguidas em 30 min, com a atendente
--    respondendo entre elas → para de responder (a loja vê a conversa normalmente).
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  n := replace(d,
    $a$  -- Pausa ativa (inclui horário de feriado): a loja não está aberta pra pedido agora.$a$,
    $b$  -- 15/12: loop com robô de outra empresa (mesma frase do cliente 3x seguidas, atendente no meio)
  if (select count(*) = 3 and count(distinct lower(trim(u.conteudo))) = 1 and min(length(u.conteudo)) >= 12
        from (select i.conteudo from mensagens i where i.conversa_id = v_cv.id and i.direcao = 'incoming'
                and i.created_at > now() - interval '30 minutes' order by i.created_at desc limit 3) u)
     and (select count(*) from mensagens a where a.conversa_id = v_cv.id and a.metadata->>'atendente' = 'true'
            and a.created_at > now() - interval '30 minutes') >= 2 then
    return jsonb_build_object('seguir', false, 'motivo', 'loop_outro_robo');
  end if;
  -- Pausa ativa (inclui horário de feriado): a loja não está aberta pra pedido agora.$b$);
  if n = d then raise exception 'ponto de inserção não encontrado em whatsapp_atendente_preparar'; end if;
  execute n;
end $mig$;
