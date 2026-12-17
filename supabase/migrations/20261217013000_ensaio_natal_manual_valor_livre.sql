-- Ensaio manual: o Lucas pode mudar o valor na hora de cobrar/entregar (ex.: Nala, 2 fotos por R$ 14,90).
-- Sem p_valor continua o preço do pacote (1 = 9,90 · até 3 = 19,90 · até 6 = 34,90).
do $$
declare d text;
begin
  d := pg_get_functiondef('public.ensaio_natal_manual_cobrar(uuid,text[])'::regprocedure);
  d := replace(d, 'p_estilos text[])', 'p_estilos text[], p_valor numeric DEFAULT NULL::numeric)');
  d := replace(d, 'v_valor := _ensaio_natal_manual_valor(array_length(v_est, 1));',
    'v_valor := coalesce(p_valor, _ensaio_natal_manual_valor(array_length(v_est, 1)));
  if v_valor < 1 or v_valor > 500 then raise exception ''Valor inválido''; end if;');
  drop function public.ensaio_natal_manual_cobrar(uuid, text[]);
  execute d;

  d := pg_get_functiondef('public.ensaio_natal_manual_entregar(uuid,text[])'::regprocedure);
  d := replace(d, 'p_estilos text[] DEFAULT NULL::text[])', 'p_estilos text[] DEFAULT NULL::text[], p_valor numeric DEFAULT NULL::numeric)');
  d := replace(d, 'update ensaio_natal set pago_em = coalesce(pago_em, now()) where id = p_id;',
    'update ensaio_natal set pago_em = coalesce(pago_em, now()), valor = coalesce(p_valor, valor) where id = p_id;');
  drop function public.ensaio_natal_manual_entregar(uuid, text[]);
  execute d;
end $$;

revoke all on function public.ensaio_natal_manual_cobrar(uuid, text[], numeric) from public, anon;
revoke all on function public.ensaio_natal_manual_entregar(uuid, text[], numeric) from public, anon;
grant execute on function public.ensaio_natal_manual_cobrar(uuid, text[], numeric) to authenticated;
grant execute on function public.ensaio_natal_manual_entregar(uuid, text[], numeric) to authenticated;
