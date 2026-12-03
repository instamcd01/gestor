-- Primeiros passos: "Ligar o site" só conta como feito com o módulo Loja Online (04/12; sem ele o site não abre).
CREATE OR REPLACE FUNCTION public.primeiros_passos_loja()
 RETURNS jsonb LANGUAGE sql STABLE SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'dados_loja',   coalesce((select nullif(trim(e.telefone), '') is not null and nullif(trim(e.endereco), '') is not null
                               from empresas e where e.id = get_empresa_id()), false),
    'horario',      coalesce((select e.horario_funcionamento is not null from empresas e where e.id = get_empresa_id()), false),
    'produtos',     exists (select 1 from produtos p where p.empresa_id = get_empresa_id() and p.deleted_at is null),
    'entrega',      exists (select 1 from zonas_entrega z where z.empresa_id = get_empresa_id()),
    'equipe',       (select count(*) from usuarios u where u.empresa_id = get_empresa_id()) > 1,
    'primeira_venda', exists (select 1 from pedidos v where v.empresa_id = get_empresa_id()),
    'site',         coalesce((select e.catalogo_ativo and e.catalogo_slug is not null
                                     and public.modulo_ativo(e.id, 'loja_online')
                               from empresas e where e.id = get_empresa_id()), false)
  );
$function$;
