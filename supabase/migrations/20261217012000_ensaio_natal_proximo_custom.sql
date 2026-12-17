-- 17/12: proximo devolve resultados.custom (prompt sob medida) e sem_moldura na linha manual,
-- e só entrega a linha manual com foto da pessoa depois que ela foi baixada.
do $do$
declare f text;
begin
  f := pg_get_functiondef('public.ensaio_natal_proximo'::regproc);
  if position('''custom''' in f) = 0 then
    f := replace(f, $a$'pendentes', case when v.tipo = 'manual' then v.resultados->'pendentes' end,$a$,
      $a$'pendentes', case when v.tipo = 'manual' then v.resultados->'pendentes' end,
    'custom', case when v.tipo = 'manual' then v.resultados->'custom' end,
    'sem_moldura', case when v.tipo = 'manual' then coalesce((v.resultados->>'sem_moldura')::boolean, false) end,$a$);
  end if;
  if position('tipo <> ''manual'' or tutor_media_id is null' in f) = 0 then
    f := replace(f, $a$and (p_manual or tipo <> 'manual')$a$,
      $a$and (p_manual or tipo <> 'manual') and (tipo <> 'manual' or tutor_media_id is null or tutor_b64_media = tutor_media_id)$a$);
  end if;
  execute f;
end $do$;
