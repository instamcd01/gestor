-- 99Food: o número virtual da 99 (fixo com 0 + DDD, ex. 021 2391-5463, só liga com o ramal
-- do pedido) não é o telefone do cliente. Passa a contar como placeholder, igual ao 0800 do
-- iFood: o celular real substitui e um placeholder nunca sobrescreve número real.
create or replace function public._telefone_eh_placeholder(p text)
 returns boolean
 language sql
 immutable
as $function$
  select p is null or btrim(p) = ''
      or btrim(p) ~ '^0800'
      or btrim(p) ~ '^0[1-9][0-9]'
      or p like 'x99-%'
      or p like 'kyte-sem-numero%'
      or length(regexp_replace(p, '\D', '', 'g')) < 10
$function$;
