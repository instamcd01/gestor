-- INARI (04/12): custo da OpenAI da atendente contado por loja (decisão 03/12: cobrado à parte).
-- O coletor (função ia-uso-coletar, a cada 5 min pelo pg_cron) lê as execuções do robô da atendente
-- (jJ1pRnb7TQDgIajk) no n8n, tira os tokens de cada chamada (resposta, foto, áudio) e grava aqui.
-- Custo = tokens × preço de tabela (ia_precos). A resposta da atendente não informa os tokens em cache,
-- então o valor é o TETO (o gasto real na OpenAI fica um pouco abaixo).

create table if not exists public.ia_precos (
  modelo text primary key,
  usd_entrada_m numeric not null,        -- US$ por 1 milhão de tokens de entrada
  usd_entrada_cache_m numeric,           -- US$ por 1 milhão de tokens em cache (quando informado)
  usd_saida_m numeric not null,          -- US$ por 1 milhão de tokens de saída
  atualizado_em timestamptz not null default now()
);
insert into public.ia_precos (modelo, usd_entrada_m, usd_entrada_cache_m, usd_saida_m) values
  ('gpt-4.1', 2.00, 0.50, 8.00),
  ('gpt-4o-mini-transcribe', 1.25, null, 5.00)
on conflict (modelo) do nothing;

create table if not exists public.ia_uso (
  id bigserial primary key,
  empresa_id uuid references public.empresas(id) on delete cascade,
  conversa_id uuid,
  origem text not null default 'atendente',
  etapa text not null,                   -- resposta | foto | audio
  modelo text not null,
  tokens_entrada integer not null default 0,
  tokens_cache integer not null default 0,
  tokens_saida integer not null default 0,
  custo_usd numeric(12,6) not null default 0,
  n8n_execucao bigint not null,
  seq integer not null default 0,
  quando timestamptz not null,
  criado_em timestamptz not null default now(),
  unique (n8n_execucao, etapa, seq)
);
create index if not exists ia_uso_empresa_quando on public.ia_uso (empresa_id, quando);

-- Execuções já lidas (inclusive as sem gasto), pra não ler de novo.
create table if not exists public.ia_uso_execucoes (
  n8n_execucao bigint primary key,
  workflow_id text not null,
  lido_em timestamptz not null default now()
);

alter table public.ia_precos enable row level security;
alter table public.ia_uso enable row level security;
alter table public.ia_uso_execucoes enable row level security;
revoke all on public.ia_precos, public.ia_uso, public.ia_uso_execucoes from anon, authenticated;

-- Segredo do agendador → função.
do $$
begin
  if not exists (select 1 from vault.secrets where name = 'ia_uso_segredo') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(24), 'hex'), 'ia_uso_segredo');
  end if;
end $$;

create or replace function public.ia_uso_conferir_segredo(p_segredo text)
returns boolean language sql security definer set search_path to 'public' as $$
  select coalesce(p_segredo, '') <> ''
     and p_segredo = (select decrypted_secret from vault.decrypted_secrets where name = 'ia_uso_segredo');
$$;
revoke all on function public.ia_uso_conferir_segredo(text) from public, anon, authenticated;

-- Resumo por loja e mês (pra cobrança e pro painel). Só dono da plataforma / service role.
create or replace function public.ia_uso_resumo(p_mes date default date_trunc('month', now() at time zone 'America/Sao_Paulo')::date)
returns table (empresa_id uuid, loja text, chamadas_modelo bigint, fotos bigint, audios bigint,
               conversas bigint, tokens_entrada bigint, tokens_saida bigint, custo_usd numeric, custo_brl numeric)
language sql security definer set search_path to 'public' as $$
  select u.empresa_id, e.nome,
         count(*) filter (where u.etapa = 'resposta'), count(*) filter (where u.etapa = 'foto'),
         count(*) filter (where u.etapa = 'audio'), count(distinct u.conversa_id),
         sum(u.tokens_entrada)::bigint, sum(u.tokens_saida)::bigint,
         round(sum(u.custo_usd), 4),
         round(sum(u.custo_usd) * coalesce((select nullif(valor, '')::numeric from plataforma_parametros where nome = 'usd_brl'), 5.5), 2)
    from ia_uso u left join empresas e on e.id = u.empresa_id
   where u.quando >= (p_mes::timestamp at time zone 'America/Sao_Paulo')
     and u.quando < ((p_mes + interval '1 month')::timestamp at time zone 'America/Sao_Paulo')
   group by u.empresa_id, e.nome
   order by 9 desc;
$$;
revoke all on function public.ia_uso_resumo(date) from public, anon, authenticated;

-- Agendador: a cada 5 min (o n8n guarda as execuções por pouco tempo).
-- Aplicado à parte, depois de cadastrar os segredos N8N_API_KEY/N8N_URL da função.
select cron.schedule('ia-uso-coletar', '*/5 * * * *', $c$
  select net.http_post(
    url := 'https://dwswpwxnzjgoohucngbb.supabase.co/functions/v1/ia-uso-coletar',
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-ia-uso',
      (select decrypted_secret from vault.decrypted_secrets where name = 'ia_uso_segredo')),
    timeout_milliseconds := 60000)
$c$);

insert into public.plataforma_parametros (nome, valor, descricao)
values ('usd_brl', '5.50', 'Cotação do dólar usada no custo da OpenAI por loja (ia_uso_resumo). Ajustar quando mudar muito.')
on conflict (nome) do nothing;
