do $$
declare d text; alvo text := $a$           and not exists (select 1 from pedidos p where p.cliente_id = b.cliente_id and p.created_at >= b.criado_em))$a$;
begin
  d := pg_get_functiondef('public.campanhas_pendentes_envio_automatico'::regproc);
  if position(alvo in d) = 0 then raise exception 'ponto não encontrado'; end if;
  d := replace(d, alvo, $b$           and not exists (select 1 from pedidos p where p.cliente_id = b.cliente_id and p.created_at >= b.criado_em)
           -- 01/12 (auditoria): não lembrar carrinho de quem está conversando com a loja agora (Rayssa 26/11) nem de fornecedor.
           and not exists (select 1 from conversas cv join mensagens m on m.conversa_id = cv.id
                            where cv.empresa_id = b.empresa_id and m.created_at > now() - interval '3 hours'
                              and right(regexp_replace(cv.telefone, '\D', '', 'g'), 10) = right(regexp_replace(b.telefone, '\D', '', 'g'), 10))
           and public._whatsapp_nao_atender(b.empresa_id, b.telefone) is null)$b$);
  execute d;
end $$;
