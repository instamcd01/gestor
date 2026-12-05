-- 05/12: food99_enviar_itens mandava até 500 itens por uploadGrocery; com a troca em massa dos preços
-- (639 itens igualados ao iFood) a 99 estourou o timeout de 60 s em todas as tentativas.
-- Aplicado no banco trocando, dentro da própria função, 'order by s.solicitado_em limit 500' por 'limit 50'
-- (via pg_get_functiondef + replace + execute, sem mudar mais nada).
do $$
declare d text := pg_get_functiondef('public.food99_enviar_itens'::regproc);
begin
  if position('order by s.solicitado_em limit 500' in d) > 0 then
    execute replace(d, 'order by s.solicitado_em limit 500', 'order by s.solicitado_em limit 50');
  end if;
end $$;
