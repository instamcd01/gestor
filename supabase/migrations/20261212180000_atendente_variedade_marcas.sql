-- 12/12 (Lucas: "ela está dando poucas variedades... com mais opções aumenta a chance do cliente comprar"):
-- Beatris pediu "ração filhote porte grande" e veio só Quatree Gourmet; Nathalia "natural gato castrado" e veio só 1.
-- Causa: a busca só aceitava produto com o porte escrito no nome; ração "Para Cães Filhotes" (todos os portes) ficava fora.
-- _atendente_variedade: quando o cliente pede uma CATEGORIA sem marca e a lista tem menos de 3 marcas, completa até
-- 4 itens com as marcas mais vendidas (90 dias) que servem: mesma espécie e fase, porte igual ou "todos os portes", com estoque.
create or replace function public._atendente_variedade(p_empresa_id uuid, p_consulta text, p_itens jsonb, p_mensagem_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare
  q text := lower(unaccent(coalesce(p_consulta, '')));
  v_tipo text;
  v_gato boolean; v_cao boolean;
  v_fase text; v_porte text;
  v_marcas text[];
  v_falta int;
  v_out jsonb;
begin
  if p_itens is null or jsonb_array_length(p_itens) = 0 or jsonb_array_length(p_itens) >= 4 then return '[]'::jsonb; end if;
  v_tipo := case when q ~ '\mrac(ao|oes)\M' and q !~ 'umida|sache|pate|lata' then 'Ração'
                 when q ~ '\mareia|granulad' then 'Areia' end;
  if v_tipo is null then return '[]'::jsonb; end if;
  -- cliente citou marca -> respeita (a lista de tamanhos/sabores da marca cuida disso)
  if exists (select 1 from regexp_split_to_table(q, '[^a-z]+') w
              where length(w) >= 4 and w not in ('racao','racoes','areia','sache','saches','gato','gatos','caes','cachorro','filhote','filhotes',
                                                  'adulto','adultos','castrado','castrados','castrada','porte','pequeno','medio','grande','senior',
                                                  'natural','naturais','premium','super','saco','grande','frango','carne','salmao','peixe','cordeiro')
                and exists (select 1 from produtos pm where pm.empresa_id = p_empresa_id and pm.ativo and pm.deleted_at is null
                              and lower(unaccent(coalesce(pm.marca, ''))) ~ ('\m' || w))) then
    return '[]'::jsonb;
  end if;

  v_gato := q ~ '\mgat'; v_cao := q ~ '\m(cao|caes|cachorr|dog|cadel)';
  v_fase := case when q ~ 'filhot' then 'filhote' when q ~ 'castrad' then 'castrado' when q ~ 'senior|idos|velh' then 'senior'
                 when q ~ 'adult' then 'adulto' end;
  v_porte := case when q ~ '\m(pequen|mini)' then 'pequeno' when q ~ '\mmedi' then 'medio' when q ~ '\mgrande' then 'grande' end;

  select array_agg(distinct lower(coalesce(pr.marca, ''))) into v_marcas
    from jsonb_array_elements(p_itens) i join produtos pr on pr.id = (i->>'id')::uuid;
  if coalesce(array_length(v_marcas, 1), 0) >= 3 then return '[]'::jsonb; end if;
  v_falta := 4 - jsonb_array_length(p_itens);

  with cand as (
    select pr.id, pr.nome, pr.preco, pr.preco_promocional, lower(coalesce(pr.marca, '')) marca, lower(unaccent(pr.nome)) n,
           (select coalesce(sum(ip.quantidade), 0) from itens_pedido ip join pedidos pe on pe.id = ip.pedido_id
             where ip.produto_id = pr.id and pe.created_at > now() - interval '90 days' and pe.status <> 'cancelado') vendas
      from produtos pr
     where pr.empresa_id = p_empresa_id and pr.ativo and pr.deleted_at is null and coalesce(pr.exibir_no_catalogo, true)
       and pr.nome ilike (v_tipo || '%')
       and lower(coalesce(pr.marca, '')) <> all (coalesce(v_marcas, '{}'))
       and (coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = pr.id), 0) + _atendente_reservado(pr.id, p_mensagem_id)) > 0
       and lower(unaccent(pr.nome)) !~ '\mgranel\M'
       and not exists (select 1 from jsonb_array_elements(p_itens) i where (i->>'id')::uuid = pr.id)
  ), filtro as (
    select * from cand
     where (not v_gato or n ~ '\mgat')
       and (not v_cao or (n ~ '\m(caes|cao|cachorr)' and n !~ '\mgat'))
       and (v_tipo <> 'Ração' or v_gato or v_cao)                          -- ração sem espécie: não arrisca
       and n !~ '(psitac|passar|roedor|peixe ornamental|coelh|hamster|calopsita)'
       and case v_fase
             when 'filhote'  then n ~ 'filhot'
             when 'castrado' then n ~ 'castrad'
             when 'senior'   then n ~ '(senior|7\+|idos)'
             when 'adulto'   then n ~ 'adult' and n !~ '(filhot|senior)'
             else true end
       and n !~ '(raca especifica|light|obes|urinar|renal|gastro|hipoaler|dermato|veterin)'   -- linha específica só se pedirem
       and case v_porte
             when 'pequeno' then n ~ '(pequen|mini)' or n !~ '(pequen|medio|mini|grande|gigante)'
             when 'medio'   then n ~ 'medio' or n !~ '(pequen|medio|mini|grande|gigante)'
             when 'grande'  then n ~ 'grande' or n !~ '(pequen|medio|mini|grande|gigante)'
             else true end
  ), uma_por_marca as (
    select distinct on (marca) * from filtro order by marca, vendas desc, preco desc
  )
  select coalesce(jsonb_agg(jsonb_build_object('pid', id, 'nome', nome, 'preco', preco, 'promo', preco_promocional) order by vendas desc), '[]'::jsonb)
    into v_out
    from (select * from uma_por_marca order by vendas desc limit v_falta) x;
  return v_out;
end $$;
revoke all on function public._atendente_variedade(uuid, text, jsonb, uuid) from public, anon, authenticated;

-- Ajustes aplicados em seguida (mesmo dia): porte => cão; "saco grande"/"Nkg" => só pacotes >= 7 kg; Ambientes Internos fora
-- em porte médio/grande; pacote MAIOR de cada marca; marcas ordenadas pelas vendas da marca (90 dias); até 5 itens na lista.
-- A versão final da função está no banco (pg_get_functiondef('_atendente_variedade(uuid,text,jsonb,uuid)')).
-- Integração em whatsapp_atendente_buscar_produto, logo depois de montar v_lista/v_itens (n <= 3) e antes do bloco
-- "Tamanhos do mesmo produto": chama _atendente_variedade e acrescenta os itens na lista numerada, em v_itens (ultima_lista,
-- que a imagem e o fechamento usam) e em produtos, com a dica lista_com_varias_marcas. Original em
-- _backup_funcoes 'whatsapp_atendente_buscar_produto_12_12_antes_variedade'.
