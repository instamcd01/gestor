create table if not exists public.fiscal_config (
  empresa_id uuid primary key references empresas(id) on delete cascade,
  ativo boolean not null default false,
  emitir_automatico boolean not null default false,
  ambiente smallint not null default 2 check (ambiente in (1,2)),
  crt smallint not null default 1 check (crt in (1,2,3,4)),
  razao_social text, nome_fantasia text, cnpj text, ie text,
  logradouro text, numero text, complemento text, bairro text,
  cod_municipio text, municipio text, uf text, cep text, telefone text,
  serie_nfce int not null default 1,
  proximo_numero_homolog int not null default 1,
  proximo_numero_producao int not null default 1,
  csc_id_homolog text, csc_segredo_homolog text,
  csc_id_producao text, csc_segredo_producao text,
  updated_at timestamptz not null default now()
);
comment on table public.fiscal_config is 'Configuração fiscal (NFC-e) por loja. CSC fica no Vault: aqui só o nome do segredo.';
alter table public.fiscal_config enable row level security;
drop policy if exists fiscal_config_leitura on public.fiscal_config;
create policy fiscal_config_leitura on public.fiscal_config for select to authenticated using (empresa_id = get_empresa_id());

create table if not exists public.notas_fiscais (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references empresas(id) on delete cascade,
  pedido_id uuid references pedidos(id) on delete set null,
  modelo smallint not null default 65,
  ambiente smallint not null,
  serie int not null,
  numero int not null,
  chave text unique,
  status text not null default 'fila' check (status in ('fila','enviando','autorizada','rejeitada','erro','cancelada','inutilizada')),
  cstat text, motivo text, protocolo text,
  valor_total numeric(12,2),
  xml text, qrcode_url text,
  tentativas int not null default 0,
  emitida_em timestamptz, cancelada_em timestamptz, cancelamento_protocolo text, cancelamento_motivo text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (empresa_id, modelo, ambiente, serie, numero)
);
create index if not exists notas_fiscais_pedido_idx on public.notas_fiscais(pedido_id);
create index if not exists notas_fiscais_fila_idx on public.notas_fiscais(status) where status in ('fila','enviando','erro');
alter table public.notas_fiscais enable row level security;
drop policy if exists notas_fiscais_leitura on public.notas_fiscais;
create policy notas_fiscais_leitura on public.notas_fiscais for select to authenticated using (empresa_id = get_empresa_id());

alter table public.produtos
  add column if not exists cest text,
  add column if not exists cfop text,
  add column if not exists csosn text,
  add column if not exists origem_mercadoria smallint not null default 0,
  add column if not exists ncm_fonte text;
comment on column public.produtos.ncm_fonte is 'De onde veio o NCM: produto (digitado), nota_compra (XML do fornecedor), fracionado (pai), mesma_marca, categoria (padrão — contador conferir).';

create or replace function public.fiscal_regra_item(p_ncm text, p_csosn text, p_cfop text, p_cest text)
returns jsonb language sql immutable as $$
  select case when coalesce(p_ncm,'') like '2309%' then
    jsonb_build_object('csosn', coalesce(nullif(p_csosn,''),'500'), 'cfop', coalesce(nullif(p_cfop,''),'5405'), 'cest', coalesce(nullif(p_cest,''),'2200100'))
  else
    jsonb_build_object('csosn', coalesce(nullif(p_csosn,''),'102'), 'cfop', coalesce(nullif(p_cfop,''),'5102'), 'cest', nullif(p_cest,''))
  end
$$;

create or replace function public.fiscal_reservar_numero(p_empresa uuid, p_ambiente smallint)
returns table(serie int, numero int) language plpgsql security definer set search_path to 'public' as $$
begin
  if p_ambiente = 1 then
    return query update fiscal_config c set proximo_numero_producao = c.proximo_numero_producao + 1, updated_at = now()
      where c.empresa_id = p_empresa returning c.serie_nfce, c.proximo_numero_producao - 1;
  else
    return query update fiscal_config c set proximo_numero_homolog = c.proximo_numero_homolog + 1, updated_at = now()
      where c.empresa_id = p_empresa returning c.serie_nfce, c.proximo_numero_homolog - 1;
  end if;
end $$;
revoke all on function public.fiscal_reservar_numero(uuid, smallint) from public, anon, authenticated;

insert into public.fiscal_config (empresa_id, crt, razao_social, nome_fantasia, cnpj, ie, logradouro, numero, bairro, cod_municipio, municipio, uf, cep, telefone)
values ('3bce0e24-2868-49f3-a9dd-eed921ffc8e4', 1, 'Delivery Pet RJ', 'Delivery Pet', '52816710000198', '14346830',
        'Rua Francisco Inacio', '309', 'Campo Grande', '3304557', 'Rio de Janeiro', 'RJ', '23075640', '21971509079')
on conflict (empresa_id) do nothing;
