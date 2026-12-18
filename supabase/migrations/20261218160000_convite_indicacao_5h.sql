-- 18/12 (Lucas): convite de indicação (site e iFood) chegava 1 h depois da entrega, colado no
-- presente de Natal (convite do ensaio, que sai na entrega) — informação demais junta.
-- Agora sai 5 h depois da entrega e só entre 8h e 20h (com 5 h de atraso, entrega da noite
-- cairia de madrugada; fica pra manhã seguinte, ainda dentro da janela de 23 h).
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.campanhas_pendentes_envio_automatico'::regproc);
  if position('h.entregue_em <= now() - interval ''5 hours''' in d) > 0 then return; end if;
  n := replace(d, 'where h.entregue_em <= now() - interval ''1 hour''',
    'where h.entregue_em <= now() - interval ''5 hours''
        and extract(hour from now() at time zone ''America/Sao_Paulo'') between 8 and 19');
  if n = d then raise exception 'trecho não encontrado em campanhas_pendentes_envio_automatico'; end if;
  execute n;
end $$;
