-- INARI: página de venda do vendedor (inari.lukz.com.br/conheca?ref=<vendedor>).
--
-- 1) assinaturas.fundadora: marca as lojas fundadoras (10 vagas até 31/03/2027).
--    Marcar na mão ao criar a loja fundadora (junto com estender teste_fim).
-- 2) inari_vagas_fundadoras(): quantas vagas restam (pública, só devolve um número).
-- 3) inari_leads + registrar_lead_inari(): grava a visita e o clique no WhatsApp
--    com o código do vendedor (ref), pra saber de onde veio cada lead e pagar a
--    comissão certa (vale quem registrou o lead primeiro, decisão 04/12).
--    Sem dado pessoal: só ref, tipo do evento, página e um id anônimo do aparelho.

alter table public.assinaturas
  add column if not exists fundadora boolean not null default false;

comment on column public.assinaturas.fundadora is
  'Loja fundadora da INARI (10 vagas até 31/03/2027): preço travado 12 meses, implantação Assistida grátis, 30 dias de teste. Marcar na mão.';

create or replace function public.inari_vagas_fundadoras()
returns integer
language sql
stable
security definer
set search_path = public
as $$
  select greatest(0, 10 - count(*))::int
  from public.assinaturas
  where fundadora and status <> 'cancelada';
$$;

revoke all on function public.inari_vagas_fundadoras() from public;
grant execute on function public.inari_vagas_fundadoras() to anon, authenticated, service_role;

create table if not exists public.inari_leads (
  id bigint generated always as identity primary key,
  ref text,
  tipo text not null check (tipo in ('visita', 'whatsapp', 'plano')),
  detalhe text,
  pagina text,
  visitante text,
  criado_em timestamptz not null default now()
);

create index if not exists inari_leads_ref_idx on public.inari_leads (ref, criado_em desc);

alter table public.inari_leads enable row level security;
-- Sem policies: ninguém lê nem escreve direto; só a função abaixo grava e o
-- service role (painel da plataforma) lê.

comment on table public.inari_leads is
  'Eventos da página de venda da INARI (/conheca): visita e clique no WhatsApp, com o código do vendedor (ref).';

create or replace function public.registrar_lead_inari(
  p_ref text,
  p_tipo text,
  p_detalhe text default null,
  p_pagina text default null,
  p_visitante text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ref text := nullif(lower(regexp_replace(coalesce(p_ref, ''), '[^a-zA-Z0-9_-]', '', 'g')), '');
  v_visitante text := left(regexp_replace(coalesce(p_visitante, ''), '[^a-zA-Z0-9-]', '', 'g'), 40);
begin
  if p_tipo not in ('visita', 'whatsapp', 'plano') then
    return;
  end if;

  -- Visita repetida do mesmo aparelho no mesmo dia conta uma vez só.
  if p_tipo = 'visita' and v_visitante <> '' and exists (
    select 1 from public.inari_leads
    where visitante = v_visitante and tipo = 'visita'
      and criado_em > now() - interval '1 day'
  ) then
    return;
  end if;

  insert into public.inari_leads (ref, tipo, detalhe, pagina, visitante)
  values (left(v_ref, 40), p_tipo, left(p_detalhe, 80), left(p_pagina, 120), nullif(v_visitante, ''));
end;
$$;

revoke all on function public.registrar_lead_inari(text, text, text, text, text) from public;
grant execute on function public.registrar_lead_inari(text, text, text, text, text) to anon, authenticated, service_role;
