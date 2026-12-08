-- 08/12: a trava do "não tenho" comparava só o nome: Maxicam 4mg em falta batia no de 2mg, Golden porte grande batia na de porte pequeno.
-- Agora usa a dose, o porte e o tamanho da busca feita nesta mesma resposta.
do $mig$
declare v_def text; v_n int; r record;
begin
  insert into _backup_funcoes (nome, def, em) values ('whatsapp_atendente_conferir_nao_tem_08_12_antes', pg_get_functiondef('public.whatsapp_atendente_conferir_nao_tem'::regproc), now());
  for r in select * from (values
    (1, $a$  v_prod text;$a$, $b$  v_prod text;
  v_cons text;
  v_mg text;
  v_kg text;
  v_porte text;$b$),
    (2, $a$      select p.nome into v_prod$a$, $b$      select lower(unaccent(b->>'consulta')) into v_cons
      from mensagens m join conversas cv on cv.id = m.conversa_id, jsonb_array_elements(coalesce(cv.contexto->'buscas', '[]'::jsonb)) b
      where m.id = p_mensagem_id and b->>'mensagem_id' = p_mensagem_id::text
        and (select bool_and(lower(unaccent(b->>'consulta')) ~ ('\m' || w)) from unnest(v_pal) w)
      order by (b->>'em')::timestamptz limit 1;
      v_mg := substring(v_cons from '(\d+(?:[.,]\d+)?)\s*mg\M');
      v_kg := case when v_cons ~ '\mrac(ao|oes)\M|\marei|porte|adult|filhote|castrad' then substring(v_cons from '(\d+(?:[.,]\d+)?)\s*(?:kg|kilos?|quilos?)\M') end;
      v_porte := case when v_cons ~ 'grande' then 'grande' when v_cons ~ '\mmedi[oa]' then 'medi' when v_cons ~ 'pequen' then '(pequen|\mmini\M)' end;
      select p.nome into v_prod$b$),
    (3, $a$        and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = p.id), 0) > 0$a$,
     $b$        and (v_mg is null or lower(p.nome) ~ ('\m' || regexp_replace(v_mg, '[.,]', '[.,]') || '\s*mg\M'))
        and (v_kg is null or lower(p.nome) ~ ('\m' || regexp_replace(v_kg, '[.,]', '[.,]') || '\s*kg\M'))
        and (v_porte is null or v_porte <> 'grande' and lower(unaccent(p.nome)) !~ '(pequen|\mmini\M|medi[oa]|grande)' or lower(unaccent(p.nome)) ~ v_porte)
        and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = p.id), 0) > 0$b$)
  ) as e(ord, de, para) order by ord loop
    v_def := replace(pg_get_functiondef('public.whatsapp_atendente_conferir_nao_tem'::regproc), E'\r', '');
    v_n := (length(v_def) - length(replace(v_def, r.de, ''))) / length(r.de);
    if v_n <> 1 then raise exception 'troca %: % vezes', r.ord, v_n; end if;
    execute replace(v_def, r.de, r.para);
  end loop;
end $mig$;
