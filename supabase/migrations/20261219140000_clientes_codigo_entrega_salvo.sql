-- Código de entrega salvo no cliente (pedido do Lucas, 19/12).
-- O código de confirmação do iFood/99 é sempre o mesmo pra cada cliente (14 de 14 clientes
-- com 2+ confirmações usaram sempre o mesmo; parece o fim do celular da conta no marketplace,
-- que muitas vezes vem escondido). Salvo o último aceito, por canal, e o Gestor mostra
-- "Confirmar com XXXX" (um toque, na hora da entrega; continua conferido pelo marketplace)
-- e "Digitar outro código" (o cliente pode ter mudado).

alter table public.clientes
  add column if not exists codigos_entrega jsonb not null default '{}'::jsonb;

comment on column public.clientes.codigos_entrega is
  'Último código de confirmação de entrega aceito por canal: {"ifood": "8436", "99food": "1805"}. Gravado pelo gatilho trg_salvar_codigo_entrega_cliente.';

create or replace function public.salvar_codigo_entrega_cliente()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if NEW.cliente_id is null or NEW.canal_venda is null
     or coalesce(trim(NEW.codigo_confirmacao_valor), '') = '' then
    return NEW;
  end if;
  begin
    update public.clientes
       set codigos_entrega = coalesce(codigos_entrega, '{}'::jsonb)
                             || jsonb_build_object(NEW.canal_venda, trim(NEW.codigo_confirmacao_valor))
     where id = NEW.cliente_id
       and codigos_entrega ->> NEW.canal_venda is distinct from trim(NEW.codigo_confirmacao_valor);
  exception when others then
    -- salvar o código é conveniência: nunca pode desfazer a confirmação do pedido
    raise warning 'salvar_codigo_entrega_cliente: %', sqlerrm;
  end;
  return NEW;
end;
$function$;

drop trigger if exists trg_salvar_codigo_entrega_cliente on public.pedidos;
create trigger trg_salvar_codigo_entrega_cliente
  after update of codigo_confirmacao_status on public.pedidos
  for each row
  when (new.codigo_confirmacao_status = 'valido' and old.codigo_confirmacao_status is distinct from 'valido')
  execute function public.salvar_codigo_entrega_cliente();

-- Histórico: o último código aceito de cada cliente em cada canal.
update public.clientes c
   set codigos_entrega = coalesce(c.codigos_entrega, '{}'::jsonb) || x.codigos
  from (select cliente_id, jsonb_object_agg(canal_venda, cod) codigos
          from (select distinct on (p.cliente_id, p.canal_venda)
                       p.cliente_id, p.canal_venda, trim(p.codigo_confirmacao_valor) cod
                  from public.pedidos p
                 where p.codigo_confirmacao_status = 'valido'
                   and coalesce(trim(p.codigo_confirmacao_valor), '') <> ''
                   and p.cliente_id is not null and p.canal_venda is not null
                 order by p.cliente_id, p.canal_venda, p.updated_at desc) u
         group by cliente_id) x
 where c.id = x.cliente_id;
