-- Medição própria de anúncio (16/12). O Pixel da Meta só liga com "Aceitar"
-- nos cookies, então a Meta não enxerga a maioria das visitas e compras.
-- Aqui fica o nosso registro, sem mandar nada pra Meta e sem dado pessoal:
-- de onde veio a visita (utm/fbclid/gclid do link) e qual pedido saiu dela.

create table if not exists public.site_visitas_origem (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  origem text not null,           -- anuncio_meta | anuncio_google | facebook_instagram | outro
  utm_source text,
  utm_medium text,
  utm_campaign text,
  utm_content text,
  tem_fbclid boolean not null default false,
  tem_gclid boolean not null default false,
  pagina text,
  created_at timestamptz not null default now()
);
create index if not exists site_visitas_origem_empresa_data on public.site_visitas_origem (empresa_id, created_at desc);
alter table public.site_visitas_origem enable row level security;

-- Sem FK pra pedidos de propósito (FK nova em pedidos pode quebrar embed do PostgREST).
create table if not exists public.pedidos_origem_site (
  pedido_id uuid primary key,
  empresa_id uuid not null,
  visita_id uuid not null references public.site_visitas_origem(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists pedidos_origem_site_visita on public.pedidos_origem_site (visita_id);
alter table public.pedidos_origem_site enable row level security;

-- Só o servidor do site (service role) escreve; o dono da loja lê as da própria empresa.
drop policy if exists site_visitas_origem_le_empresa on public.site_visitas_origem;
create policy site_visitas_origem_le_empresa on public.site_visitas_origem
  for select to authenticated using (empresa_id = public.get_empresa_id());
drop policy if exists pedidos_origem_site_le_empresa on public.pedidos_origem_site;
create policy pedidos_origem_site_le_empresa on public.pedidos_origem_site
  for select to authenticated using (empresa_id = public.get_empresa_id());
revoke all on public.site_visitas_origem, public.pedidos_origem_site from anon;

-- Conversas do WhatsApp que começaram por anúncio "clique pra WhatsApp":
-- a Meta manda `referral` na primeira mensagem (source_id = id do anúncio).
create or replace view public.anuncio_whatsapp_conversas
with (security_invoker = true) as
select
  w.empresa_id,
  w.recebido_em,
  m->>'from' as telefone,
  m->'referral'->>'source_id' as anuncio_id,
  m->'referral'->>'source_type' as tipo_origem,
  m->'referral'->>'headline' as titulo,
  m->'referral'->>'ctwa_clid' as ctwa_clid,
  m->'text'->>'body' as primeira_mensagem
from public.whatsapp_webhook_eventos w
cross join lateral jsonb_array_elements(coalesce(w.payload->'value'->'messages', '[]'::jsonb)) m
where m ? 'referral';

comment on view public.anuncio_whatsapp_conversas is
  'Conversas vindas de anúncio clique-pra-WhatsApp (referral da Meta). Cruzar telefone com pedidos/ensaio_natal pra saber venda por anúncio.';
revoke all on public.anuncio_whatsapp_conversas from anon;

-- Funções (chave pública, como registrar_lead_inari): o site não depende da service role.
create or replace function public.registrar_origem_visita(
  p_empresa_id uuid, p_origem text, p_utm_source text, p_utm_medium text, p_utm_campaign text,
  p_utm_content text, p_fbclid boolean, p_gclid boolean, p_pagina text
) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if p_empresa_id is null or not exists (select 1 from empresas where id = p_empresa_id) then
    return null;
  end if;
  insert into site_visitas_origem (empresa_id, origem, utm_source, utm_medium, utm_campaign, utm_content, tem_fbclid, tem_gclid, pagina)
  values (
    p_empresa_id,
    case when p_origem in ('anuncio_meta','anuncio_google','facebook_instagram') then p_origem else 'outro' end,
    left(nullif(trim(p_utm_source),''),60), left(nullif(trim(p_utm_medium),''),60),
    left(nullif(trim(p_utm_campaign),''),120), left(nullif(trim(p_utm_content),''),120),
    coalesce(p_fbclid,false), coalesce(p_gclid,false), left(nullif(trim(p_pagina),''),200)
  ) returning id into v_id;
  return v_id;
end $$;
revoke all on function public.registrar_origem_visita(uuid,text,text,text,text,text,boolean,boolean,text) from public;
grant execute on function public.registrar_origem_visita(uuid,text,text,text,text,text,boolean,boolean,text) to anon, authenticated;

-- Liga o pedido do próprio cliente logado à visita (mesma loja). Ignora qualquer coisa que não bata.
create or replace function public.ligar_pedido_origem(p_pedido_id uuid, p_visita_id uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare v_empresa uuid;
begin
  select p.empresa_id into v_empresa
  from pedidos p join clientes c on c.id = p.cliente_id
  where p.id = p_pedido_id and c.auth_user_id = auth.uid();
  if v_empresa is null then return; end if;
  if not exists (select 1 from site_visitas_origem v where v.id = p_visita_id and v.empresa_id = v_empresa) then return; end if;
  insert into pedidos_origem_site (pedido_id, empresa_id, visita_id)
  values (p_pedido_id, v_empresa, p_visita_id)
  on conflict (pedido_id) do nothing;
end $$;
revoke all on function public.ligar_pedido_origem(uuid,uuid) from public;
grant execute on function public.ligar_pedido_origem(uuid,uuid) to authenticated;
