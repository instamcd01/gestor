-- Atendente: durante uma pausa, "volta" e "proxima_abertura" usavam o fim da pausa atual.
-- Com pausas grudadas (véspera 14h→00h + Natal 00h→00h) ela diria "volta 25/12 às 00:00".
-- Passa a usar loja_proxima_abertura (pula pausas encadeadas), igual ao site e à trava do pedido (12/12).
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  n := replace(d,
    $a$'volta', to_char(v_pausa.fim at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'))$a$,
    $b$'volta', coalesce(loja_proxima_abertura(v_cv.empresa_id), to_char(v_pausa.fim at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI')))$b$);
  n := replace(n,
    $a$when v_pausa.fim is not null then to_char(v_pausa.fim at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24:MI')$a$,
    $b$when v_pausa.fim is not null then coalesce(loja_proxima_abertura(v_cv.empresa_id), to_char(v_pausa.fim at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24:MI'))$b$);
  if n = d or position('volta'', coalesce(loja_proxima_abertura' in n) = 0
     or position('then coalesce(loja_proxima_abertura' in n) = 0 then
    raise exception 'trechos da pausa não encontrados em whatsapp_atendente_preparar';
  end if;
  execute n;
end $mig$;
