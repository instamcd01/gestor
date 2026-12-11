-- 10/12/2026 — 99Food: catálogo em 1 envio a cada 4 h (orientação do roteiro de integração da 99)
-- Causa: o robô abria 1 tarefa uploadGrocery por minuto (toda venda/mudança de estoque reenviava o item);
-- a fila da loja na 99 travou (166 tarefas presas desde 04/12) e a 99 seguiu com preços antigos.
-- 1) notificar_catalogo_marketplace: motivo 'estoque' não entra mais em food99_sync_pendente
--    (estoque vai pelo setStockSync, cron food99-estoque-sync).
-- 2) food99_enviar_itens: no máximo 1 uploadGrocery a cada 4 h, até 120 itens (~80 KB; >100 KB a 99 corta),
--    itens com mudança de preço/disponibilidade primeiro.
-- Aplicado em produção via apply_migration (troca de texto conferida; aborta se não achar o trecho).
do $m$
declare d text; n text;
begin
  d := pg_get_functiondef('public.notificar_catalogo_marketplace(uuid,text)'::regprocedure);
  n := replace(d,
    $a$if v_canal.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' then
      insert into food99_sync_pendente$a$,
    $a$if v_canal.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' then
      -- 10/12: estoque vai pelo setStockSync; catálogo (uploadGrocery) só pra preço/dados
      if p_motivo <> 'estoque' then
      insert into food99_sync_pendente$a$);
  n := replace(n,
    $a$on conflict (produto_id) do update set solicitado_em = now(), enviado_req = null, enviado_em = null;
    else$a$,
    $a$on conflict (produto_id) do update set solicitado_em = now(), enviado_req = null, enviado_em = null;
      end if;
    else$a$);
  if n = d or (length(n)-length(d)) < 100 then raise exception 'notificar: troca não aplicada'; end if;
  execute n;

  d := pg_get_functiondef('public.food99_enviar_itens()'::regprocedure);
  n := replace(d, $a$tipo = 'uploadGrocery_itens' and criado_em > now() - interval '90 seconds') then continue; end if;$a$,
                  $a$tipo = 'uploadGrocery_itens' and criado_em > now() - interval '4 hours') then continue; end if;
    -- 10/12: a 99 orienta 1 envio de catálogo a cada 4 h; mandar picado travou a fila deles (166 tarefas presas)$a$);
  n := replace(n, $a$order by s.solicitado_em limit 50$a$,
                  $a$order by (exists (select 1 from produto_canal pc2 where pc2.produto_id = s.produto_id and pc2.marketplace_id = c_food99 and pc2.sincronizacao_motivo_disparo = 'preco_disponibilidade')) desc, s.solicitado_em limit 120$a$);
  if n = d or position('4 hours' in n) = 0 or position('limit 120' in n) = 0 then raise exception 'enviar_itens: troca não aplicada'; end if;
  execute n;
end $m$;
