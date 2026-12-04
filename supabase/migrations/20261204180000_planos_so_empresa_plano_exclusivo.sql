-- Plano exclusivo de uma loja (ex.: plano oculto de R$ 1 pra testar a mensalidade de ponta a ponta).
-- Plano com so_empresa preenchido aparece só pra essa loja, mesmo com publico = false.
-- O site (/assinar, gestor-loja b4c7bfb) e o app usam dados_para_assinar pra listar.
alter table planos add column if not exists so_empresa uuid references empresas(id) on delete cascade;
comment on column planos.so_empresa is 'Plano exclusivo: só esta loja vê e pode assinar (publico costuma ser false). Null = regra normal de publico.';

create or replace function public.dados_para_assinar(p_empresa_id uuid)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select jsonb_build_object(
    'loja', e.nome,
    'situacao', public.assinatura_situacao(e.id),
    'plano_atual', a.plano_slug,
    'email_dono', (select u.email from usuarios u where u.empresa_id = e.id and u.papel = 'dono' order by u.created_at limit 1),
    'planos', (select jsonb_agg(jsonb_build_object('slug', pl.slug, 'nome', pl.nome, 'descricao', pl.descricao,
                 'preco_mensal', pl.preco_mensal) order by pl.ordem)
               from planos pl
               where pl.ativo and ((pl.publico and pl.so_empresa is null) or pl.so_empresa = e.id)))
  from empresas e left join assinaturas a on a.empresa_id = e.id
  where e.id = p_empresa_id;
$function$;
