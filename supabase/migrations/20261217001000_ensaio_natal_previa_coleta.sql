-- Ensaio prévia: a coleta de foto/nome da prévia fica com o fluxo da grátis (texto "a prévia"),
-- não com o do pago (que pegava qualquer tipo <> 'gratis').
do $$
declare d text := pg_get_functiondef('public._ensaio_natal_paga_interceptar(uuid)'::regprocedure); o text := d;
begin
  d := replace(d, $a$and tipo <> 'gratis' and status in ('aguardando_foto', 'aguardando_nome')$a$,
                  $a$and tipo not in ('gratis', 'previa') and status in ('aguardando_foto', 'aguardando_nome')$a$);
  if d = o then raise exception 'ensaio prévia coleta: trecho não encontrado'; end if;
  execute d;
end $$;
