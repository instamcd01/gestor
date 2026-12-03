-- Numeração de pedido por loja (03/12/2026).
-- Antes: numero_sequencial vinha de uma sequência única pra todas as lojas
-- (um pedido da Loja Teste INARI pegou o #11427 e a Delivery Pet pularia esse número).
-- Agora: cada loja tem o próprio contador. A DP continua de onde está (máximo atual + 1).
-- Ninguém busca pedido só pelo número (conferido em funções, n8n, app e site: só exibição),
-- então números iguais em lojas diferentes não quebram nada.

create table if not exists public.pedidos_numeracao (
  empresa_id uuid primary key references public.empresas(id) on delete cascade,
  ultimo bigint not null default 0
);
alter table public.pedidos_numeracao enable row level security;
-- Sem políticas: só o gatilho (security definer) mexe aqui.

insert into public.pedidos_numeracao (empresa_id, ultimo)
select empresa_id, max(numero_sequencial) from public.pedidos
where empresa_id is not null group by empresa_id
on conflict (empresa_id) do update set ultimo = greatest(public.pedidos_numeracao.ultimo, excluded.ultimo);

create or replace function public.numerar_pedido_por_loja()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if new.empresa_id is null then
    -- Sem loja (não deveria existir): mantém a sequência antiga.
    if new.numero_sequencial is null then
      new.numero_sequencial := nextval('public.pedidos_numero_sequencial_seq');
    end if;
    return new;
  end if;

  if new.numero_sequencial is null then
    insert into public.pedidos_numeracao as pn (empresa_id, ultimo) values (new.empresa_id, 1)
    on conflict (empresa_id) do update set ultimo = pn.ultimo + 1
    returning ultimo into new.numero_sequencial;
  else
    -- Número informado à mão (importação): o contador nunca fica para trás.
    insert into public.pedidos_numeracao as pn (empresa_id, ultimo) values (new.empresa_id, new.numero_sequencial)
    on conflict (empresa_id) do update set ultimo = greatest(pn.ultimo, excluded.ultimo);
  end if;
  return new;
end;
$$;

-- "a00" pra rodar antes dos outros gatilhos BEFORE INSERT.
drop trigger if exists trg_a00_numerar_pedido on public.pedidos;
create trigger trg_a00_numerar_pedido
  before insert on public.pedidos
  for each row execute function public.numerar_pedido_por_loja();

alter table public.pedidos alter column numero_sequencial drop default;

create unique index if not exists pedidos_empresa_numero_uniq
  on public.pedidos (empresa_id, numero_sequencial);
