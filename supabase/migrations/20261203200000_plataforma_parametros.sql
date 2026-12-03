-- INARI (03/12): parâmetros da PLATAFORMA (não de uma loja). Começa com o
-- WhatsApp do admin, que recebe alertas do sistema e a falha do código de
-- login. Antes o número da Delivery Pet estava fixo nos robôs do n8n;
-- valor inicial = o mesmo de hoje, então nada muda pra DP.
create table if not exists public.plataforma_parametros (
  nome text primary key,
  valor text not null,
  descricao text,
  atualizado_em timestamptz not null default now()
);

alter table public.plataforma_parametros enable row level security;
-- Sem políticas: só service role / postgres (n8n) leem e escrevem.
revoke all on public.plataforma_parametros from anon, authenticated;

insert into public.plataforma_parametros (nome, valor, descricao) values
  ('admin_whatsapp', '5521971509079',
   'WhatsApp do admin da plataforma: alertas do sistema, check-up e falha no envio do código de login')
on conflict (nome) do nothing;
