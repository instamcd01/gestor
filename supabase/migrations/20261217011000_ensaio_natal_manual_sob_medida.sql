-- Ensaio manual: pose sob medida (fora dos 6 cenários, ex.: "rosto", "deitadas") ganha número 7 e o nome do estilo,
-- pra aparecer na legenda da prévia e na lista do Pix (antes sumia: nome nulo).
create or replace function public._ensaio_natal_manual_cena(p_estilo text)
returns jsonb language sql immutable as $$
  select coalesce(case p_estilo
    when 'tutor'   then '{"n": 1, "nome": "Com a família", "pessoa": true}'
    when 'cenario' then '{"n": 2, "nome": "Na lareira", "pessoa": false}'
    when 'noel'    then '{"n": 3, "nome": "Papai Noel", "pessoa": false}'
    when 'pijama'  then '{"n": 4, "nome": "Pijama em família", "pessoa": true}'
    when 'treno'   then '{"n": 5, "nome": "Trenó na neve", "pessoa": false}'
    when 'gorro'   then '{"n": 6, "nome": "Foto de perfil (gorro)", "pessoa": false}'
  end::jsonb,
  case when p_estilo is not null then jsonb_build_object('n', 7, 'nome', initcap(replace(p_estilo, '_', ' ')), 'pessoa', true) end)
$$;
