-- Venda de balcão já nasce 'entregue' (INSERT): também entra na fila.
create or replace function public.trg_fiscal_nfce_pedido()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.status in ('saiu_para_entrega','entregue')
     and (tg_op = 'INSERT' or coalesce(old.status,'') not in ('saiu_para_entrega','entregue'))
     and exists (select 1 from fiscal_config c where c.empresa_id = new.empresa_id and c.ativo and c.emitir_automatico)
     and new.created_at > now() - interval '2 days' then
    perform fiscal_nfce_enfileirar(new.id);
  end if;
  return new;
end $$;
drop trigger if exists trg_fiscal_nfce on public.pedidos;
drop trigger if exists trg_fiscal_nfce_ins on public.pedidos;
create trigger trg_fiscal_nfce after update of status on public.pedidos for each row execute function trg_fiscal_nfce_pedido();
create trigger trg_fiscal_nfce_ins after insert on public.pedidos for each row execute function trg_fiscal_nfce_pedido();
