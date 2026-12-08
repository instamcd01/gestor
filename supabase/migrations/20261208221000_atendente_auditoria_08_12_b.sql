-- Complemento da auditoria 08/12: porte médio no lugar do grande vem direto do estoque; remédio parecido não vira sugestão.
do $mig$
declare r record; v_def text; v_n int;
begin
  for r in select * from (values
    (1, $a$  v_porte_medio boolean := false;$a$, $b$  v_porte_medio boolean := false;
  v_medios jsonb;$b$),
    (2, $a$        if v_porte_medio then p_consulta := regexp_replace($a$, $b$        if v_porte_medio then
          select jsonb_agg(jsonb_build_object('nome', x.nome, 'preco', x.preco, 'preco_promocional', x.preco_promocional, 'disponivel', true, 'produto_id', x.id)
                           order by x.acertos desc, x.kg desc nulls last, x.score_vendas desc nulls last) into v_medios
          from (select p.id, p.nome, p.preco, p.preco_promocional, p.score_vendas,
                       (select count(*) from regexp_split_to_table(lower(unaccent(p_consulta)), '[^a-z]+') w where length(w) >= 4 and lower(unaccent(p.nome)) ~ ('\m' || w)) acertos,
                       replace(substring(lower(p.nome) from '(\d+(?:[.,]\d+)?)\s*kg'), ',', '.')::numeric kg
                  from produtos p
                 where p.empresa_id = p_empresa_id and p.ativo and p.deleted_at is null and p.exibir_no_catalogo
                   and lower(unaccent(p.nome)) ~ ('^racao ' || v_mr || '\M.*\mcaes\M') and lower(unaccent(p.nome)) ~ 'medio'
                   and (lower(p.nome) ~ 'filhote') = v_fil
                   and (v_kg is null or lower(p.nome) ~ ('\m' || v_kg || '\s*kg'))
                   and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = p.id), 0) > 0) x;
        end if;
        if v_porte_medio then p_consulta := regexp_replace($b$),
    (3, $a$    v_prods := coalesce(_atendente_filtrar_remedio($a$, $b$    if v_medios is not null then v_prods := v_medios; v_fraca := false; end if;
    v_prods := coalesce(_atendente_filtrar_remedio($b$),
    (4, $a$          || case when v_duvida is not null then$a$, $b$          || case when left(lower(unaccent(v_duvida)), 3) = left(v_desconhecida, 3) then$b$),
    (5, $a$  if not coalesce((v_out->>'encontrado')::boolean, false) or v_lista is null then
    v_out := v_out || jsonb_build_object('talvez_quis_dizer'$a$, $b$  if v_desconhecida is null and (not coalesce((v_out->>'encontrado')::boolean, false) or v_lista is null) then
    v_out := v_out || jsonb_build_object('talvez_quis_dizer'$b$)
  ) as e(ord, de, para) order by ord
  loop
    select replace(pg_get_functiondef('public.whatsapp_atendente_buscar_produto'::regproc), E'\r', '') into v_def;
    v_n := (length(v_def) - length(replace(v_def, r.de, ''))) / length(r.de);
    if v_n <> 1 then raise exception 'troca %: trecho aparece % vezes', r.ord, v_n; end if;
    execute replace(v_def, r.de, r.para);
  end loop;
end $mig$;
