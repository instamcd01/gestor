-- Ensaio de Natal: o pet do ensaio entra no cadastro do cliente (tabela pets).
-- O robô chama ensaio_natal_salvar_pet depois de entregar (grátis ou pago), com a foto original do pet
-- já no Storage. Casa pelo nome dentro do cadastro do cliente; se não existir, cria.
-- pets.imagem_url só é preenchida se estiver vazia (não troca foto que a loja colocou).
-- Sem FK em ensaio_natal.pet_id: o app regrava os pets do cliente ao salvar o cadastro.

alter table ensaio_natal add column if not exists pet_id uuid;

create or replace function public.ensaio_natal_salvar_pet(p_id uuid, p_foto_path text, p_foto_link text, p_retratos text[] default null)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v ensaio_natal%rowtype;
  v_cliente uuid;
  v_pet uuid;
  v_nome text;
  v_info jsonb;
begin
  select * into v from ensaio_natal where id = p_id;
  if not found or nullif(trim(coalesce(v.pet_nome, '')), '') is null then return null; end if;
  v_nome := initcap(trim(v.pet_nome));

  -- cliente: o do ensaio; senão, o cadastro da loja com o mesmo telefone (últimos 9 dígitos)
  v_cliente := v.cliente_id;
  if v_cliente is null or not exists (select 1 from clientes where id = v_cliente and deleted_at is null) then
    select c.id into v_cliente from clientes c
     where c.empresa_id = v.empresa_id and c.deleted_at is null
       and right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 9) = right(v.telefone, 9)
     order by c.updated_at desc nulls last limit 1;
  end if;
  if v_cliente is null then return null; end if;

  v_info := jsonb_build_object('ensaio_id', v.id, 'tipo', v.tipo, 'foto_path', p_foto_path,
                               'retratos', coalesce(to_jsonb(p_retratos), '[]'::jsonb), 'em', now());

  select id into v_pet from pets
   where cliente_id = v_cliente and lower(trim(coalesce(nome, ''))) = lower(v_nome)
   order by created_at limit 1;

  if v_pet is null then
    insert into pets (cliente_id, nome, imagem_url, metadata)
    values (v_cliente, v_nome, p_foto_link,
            jsonb_build_object('origem', 'ensaio_natal_2026', 'ensaio_natal', jsonb_build_array(v_info)))
    returning id into v_pet;
  else
    update pets set
      imagem_url = case when coalesce(imagem_url, '') = '' then p_foto_link else imagem_url end,
      metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('ensaio_natal',
                   coalesce(metadata->'ensaio_natal', '[]'::jsonb) || jsonb_build_array(v_info)),
      updated_at = now()
     where id = v_pet;
  end if;

  update ensaio_natal set pet_id = v_pet, cliente_id = coalesce(cliente_id, v_cliente) where id = p_id;
  return v_pet;
end $function$;

revoke all on function public.ensaio_natal_salvar_pet(uuid, text, text, text[]) from public, anon, authenticated;
grant execute on function public.ensaio_natal_salvar_pet(uuid, text, text, text[]) to service_role;
