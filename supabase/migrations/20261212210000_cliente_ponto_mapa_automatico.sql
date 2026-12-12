-- 12/12 (pedido do Rômulo #11528 "sem ponto no mapa"): a atendente grava o
-- endereço do cliente em texto, mas latitude/longitude só eram preenchidas no
-- app (botão "Mapa"). O painel de entregas usa clientes.latitude/longitude.
--
-- Agora o banco busca o ponto sozinho no Google Geocoding (pg_net, assíncrono)
-- quando um cliente ganha/muda endereço e está sem ponto. Vale pra qualquer
-- origem (atendente, n8n, importação), não só pra atendente.
--
-- Regra de exatidão (decisão de 26/11: centro da rua/bairro não serve):
--   * location_type ROOFTOP ou RANGE_INTERPOLATED
--   * street_number do Google = número informado
--   * ponto a até 15 km da loja
--   * partial_match só é aceito se o nome da rua confere (o Google marca
--     partial_match quando o "bairro" do cliente é sub-bairro, ex.: Diana em
--     Campo Grande, mesmo achando a casa exata).
-- Fora disso fica sem ponto, como antes, e a equipe marca no mapa.
--
-- Chave: vault, segredo 'google_maps_key'. Sem ele, nada é pedido.

create table if not exists public.cliente_geocode_fila (
  cliente_id uuid primary key references public.clientes(id) on delete cascade,
  request_id bigint not null,
  endereco_consultado text not null,
  numero text not null,
  rua text not null,
  criado_em timestamptz not null default now()
);
alter table public.cliente_geocode_fila enable row level security;
revoke all on public.cliente_geocode_fila from anon, authenticated;

create or replace function public._norm_txt(p text)
returns text language sql immutable as $$
  select trim(regexp_replace(lower(translate(coalesce(p, ''),
    'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ',
    'aaaaaeeeeiiiiooooouuuucaaaaaeeeeiiiiooooouuuuc')), '[^a-z0-9]+', ' ', 'g'))
$$;

-- tira o tipo do logradouro: "R pedro leao veloso" -> "pedro leao veloso"
create or replace function public._norm_rua(p text)
returns text language sql immutable as $$
  select trim(regexp_replace(public._norm_txt(p),
    '^(r|rua|av|avenida|estr|est|estrada|tv|trav|travessa|al|alameda|pc|pca|praca|rod|rodovia|lgo|largo|via|beco|servidao)\s+', ''))
$$;

create or replace function public.cliente_geocode_pedir(p_cliente_id uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
declare
  v_key text;
  v_c clientes;
  v_cidade text;
  v_uf text;
  v_end text;
  v_req bigint;
begin
  select decrypted_secret into v_key from vault.decrypted_secrets where name = 'google_maps_key';
  if v_key is null then return; end if;

  select * into v_c from clientes where id = p_cliente_id;
  if not found or v_c.latitude is not null
     or nullif(trim(v_c.endereco), '') is null or coalesce(v_c.numero, '') !~ '\d' then
    return;
  end if;

  select e.cidade, e.estado into v_cidade, v_uf from empresas e where e.id = v_c.empresa_id;
  v_end := trim(v_c.endereco) || ', ' || trim(v_c.numero)
           || coalesce(', ' || nullif(trim(v_c.bairro), ''), '')
           || ', ' || coalesce(nullif(trim(v_c.cidade), ''), v_cidade, 'Rio de Janeiro')
           || ', ' || coalesce(nullif(trim(v_c.estado), ''), v_uf, 'RJ');

  v_req := net.http_get('https://maps.googleapis.com/maps/api/geocode/json',
             jsonb_build_object('address', v_end, 'region', 'br', 'components', 'country:BR', 'key', v_key));

  insert into cliente_geocode_fila (cliente_id, request_id, endereco_consultado, numero, rua)
  values (p_cliente_id, v_req, v_end, trim(v_c.numero), trim(v_c.endereco))
  on conflict (cliente_id) do update set request_id = excluded.request_id,
    endereco_consultado = excluded.endereco_consultado, numero = excluded.numero,
    rua = excluded.rua, criado_em = now();
end $$;
revoke all on function public.cliente_geocode_pedir(uuid) from public, anon, authenticated;

-- gatilho: nunca pode quebrar o insert/update do cliente (a atendente grava
-- o endereço dentro de whatsapp_atendente_gerar_pedido)
create or replace function public._trg_cliente_geocode()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.latitude is null and new.deleted_at is null
     and nullif(trim(new.endereco), '') is not null and coalesce(new.numero, '') ~ '\d'
     and (tg_op = 'INSERT'
          or new.endereco is distinct from old.endereco
          or new.numero is distinct from old.numero
          or new.bairro is distinct from old.bairro
          or old.latitude is not null) then
    begin
      perform cliente_geocode_pedir(new.id);
    exception when others then
      raise warning 'cliente_geocode_pedir falhou (%): %', new.id, sqlerrm;
    end;
  end if;
  return null;
end $$;

drop trigger if exists trg_cliente_geocode on public.clientes;
create trigger trg_cliente_geocode
  after insert or update of endereco, numero, bairro, latitude on public.clientes
  for each row execute function public._trg_cliente_geocode();

create or replace function public.cliente_geocode_processar()
returns integer language plpgsql security definer set search_path to 'public' as $$
declare
  f record;
  v_resp record;
  v_j jsonb;
  r jsonb;
  v_tipo text;
  v_num text;
  v_route text;
  v_lat numeric;
  v_lng numeric;
  v_loja_lat numeric;
  v_loja_lng numeric;
  v_dist_km numeric;
  v_ok boolean;
  v_motivo text;
  n integer := 0;
begin
  for f in select q.*, c.empresa_id from cliente_geocode_fila q join clientes c on c.id = q.cliente_id loop
    select status_code, content into v_resp from net._http_response where id = f.request_id;
    if not found then
      if f.criado_em < now() - interval '10 minutes' then delete from cliente_geocode_fila where cliente_id = f.cliente_id; end if;
      continue;
    end if;

    v_ok := false; v_motivo := null; v_lat := null; v_lng := null; v_dist_km := null;
    begin
      v_j := v_resp.content::jsonb;
      if v_resp.status_code <> 200 or v_j->>'status' <> 'OK' then
        v_motivo := 'google:' || coalesce(v_j->>'status', v_resp.status_code::text);
      else
        r := v_j->'results'->0;
        v_tipo := r->'geometry'->>'location_type';
        select max(c->>'long_name') filter (where c->'types' ? 'street_number'),
               max(c->>'long_name') filter (where c->'types' ? 'route')
          into v_num, v_route
          from jsonb_array_elements(r->'address_components') c;
        v_lat := (r->'geometry'->'location'->>'lat')::numeric;
        v_lng := (r->'geometry'->'location'->>'lng')::numeric;
        select latitude, longitude into v_loja_lat, v_loja_lng from empresas where id = f.empresa_id;
        if v_loja_lat is not null then
          v_dist_km := 6371 * 2 * asin(sqrt(power(sin(radians(v_lat - v_loja_lat) / 2), 2)
                         + cos(radians(v_loja_lat)) * cos(radians(v_lat)) * power(sin(radians(v_lng - v_loja_lng) / 2), 2)));
        end if;

        if v_tipo not in ('ROOFTOP', 'RANGE_INTERPOLATED') then v_motivo := 'nao_exato:' || coalesce(v_tipo, '?');
        elsif regexp_replace(coalesce(v_num, ''), '\D', '', 'g') <> regexp_replace(f.numero, '\D', '', 'g') then v_motivo := 'numero_diferente';
        elsif v_dist_km is not null and v_dist_km > 15 then v_motivo := 'longe_da_loja';
        elsif coalesce((r->>'partial_match')::boolean, false)
              and not (position(_norm_rua(f.rua) in _norm_txt(v_route)) > 0
                       or position(_norm_rua(v_route) in _norm_txt(f.rua)) > 0) then v_motivo := 'rua_diferente';
        else v_ok := true;
        end if;
      end if;
    exception when others then
      v_motivo := 'erro:' || sqlerrm;
    end;

    if v_ok then
      -- só grava se ninguém mexeu no endereço nem marcou ponto enquanto isso
      update clientes set latitude = v_lat, longitude = v_lng,
             metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('ponto_auto', jsonb_build_object(
               'em', now(), 'fonte', 'google_geocoding', 'tipo', v_tipo,
               'endereco_google', r->>'formatted_address', 'dist_loja_km', round(v_dist_km, 2))),
             updated_at = now()
       where id = f.cliente_id and latitude is null and trim(endereco) = f.rua and trim(numero) = f.numero;
      n := n + 1;
    else
      update clientes set metadata = coalesce(metadata, '{}'::jsonb) || jsonb_build_object('ponto_auto', jsonb_build_object(
               'em', now(), 'recusado', v_motivo, 'endereco_consultado', f.endereco_consultado))
       where id = f.cliente_id and latitude is null;
    end if;
    delete from cliente_geocode_fila where cliente_id = f.cliente_id;
  end loop;
  return n;
end $$;
revoke all on function public.cliente_geocode_processar() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname = 'cliente_geocode_processar';
select cron.schedule('cliente_geocode_processar', '* * * * *',
  $$select public.cliente_geocode_processar() where exists (select 1 from public.cliente_geocode_fila)$$);
