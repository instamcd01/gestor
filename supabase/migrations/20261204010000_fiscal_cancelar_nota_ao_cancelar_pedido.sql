-- NFC-e: pedido cancelado → nota cancelada sozinha (03/12/2026, pedido do Lucas após o caso #11410).
-- 1) fiscal_nfce_cancelar_do_pedido(pedido): nota autorizada há < 24 h vai pra 'cancelar' (a fila
--    'fiscal-nfce-fila' manda o evento à Sefaz em ~1 min); passou de 24 h → aviso em notificacoes
--    (falar com o contador). Nota em fila/enviando/erro: deixa seguir; quando autorizar, (3) cancela.
-- 2) gatilho em pedidos: status vira 'cancelado' (Gestor, iFood, 99, site — qualquer origem).
-- 3) fiscal_nfce_resultado: se autorizou mas o pedido já está cancelado, cancela na hora.
-- 4) fiscal_nfce_cancelamento_resultado: Sefaz recusou o cancelamento → aviso na loja.

create or replace function public.fiscal_nfce_cancelar_do_pedido(p_pedido uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_n record; v_num bigint;
begin
  select numero_sequencial into v_num from pedidos where id = p_pedido;
  for v_n in select * from notas_fiscais where pedido_id = p_pedido and status = 'autorizada' loop
    if v_n.emitida_em >= now() - interval '24 hours' then
      update notas_fiscais set status = 'cancelar',
             cancelamento_motivo = 'Pedido #' || coalesce(v_num::text, '?') || ' cancelado - venda desfeita',
             updated_at = now()
       where id = v_n.id;
    else
      insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
      values (v_n.empresa_id, 'nota_fiscal_cancelar_prazo', 'Nota fiscal não pôde ser cancelada',
              'O pedido #' || coalesce(v_num::text, '?') || ' foi cancelado, mas a NFC-e nº ' || v_n.numero ||
              ' passou do prazo de 24 h pra cancelar. Fale com o contador (cancelamento fora do prazo na Sefaz).',
              'pedido', p_pedido);
    end if;
  end loop;
end $$;
revoke all on function public.fiscal_nfce_cancelar_do_pedido(uuid) from public, anon, authenticated;

create or replace function public.trg_fiscal_nfce_pedido_cancelado()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if new.status = 'cancelado' and coalesce(old.status, '') <> 'cancelado' then
    perform fiscal_nfce_cancelar_do_pedido(new.id);
  end if;
  return new;
end $$;

drop trigger if exists trg_fiscal_nfce_cancelado on public.pedidos;
create trigger trg_fiscal_nfce_cancelado after update of status on public.pedidos
  for each row execute function public.trg_fiscal_nfce_pedido_cancelado();

create or replace function public.fiscal_nfce_resultado(p_nota uuid, p_status text, p_cstat text, p_motivo text,
  p_chave text default null, p_protocolo text default null, p_xml text default null, p_qrcode text default null)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_pedido uuid;
begin
  update notas_fiscais set status = p_status, cstat = p_cstat, motivo = left(p_motivo, 500),
    chave = coalesce(p_chave, chave), protocolo = coalesce(p_protocolo, protocolo), xml = coalesce(p_xml, xml),
    qrcode_url = coalesce(p_qrcode, qrcode_url),
    emitida_em = case when p_status = 'autorizada' then now() else emitida_em end, updated_at = now()
  where id = p_nota
  returning pedido_id into v_pedido;
  -- pedido cancelado enquanto a nota estava na fila/em envio: cancela assim que autoriza
  if p_status = 'autorizada' and exists (select 1 from pedidos where id = v_pedido and status = 'cancelado') then
    perform fiscal_nfce_cancelar_do_pedido(v_pedido);
  end if;
end $$;

create or replace function public.fiscal_nfce_cancelamento_resultado(p_nota uuid, p_ok boolean, p_cstat text, p_motivo text,
  p_protocolo text default null, p_xml text default null)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v record;
begin
  update notas_fiscais set
    status = case when p_ok then 'cancelada' else 'autorizada' end,
    cancelada_em = case when p_ok then now() else cancelada_em end,
    cancelamento_protocolo = coalesce(p_protocolo, cancelamento_protocolo),
    cancelamento_xml = case when p_ok then p_xml else cancelamento_xml end,
    motivo = case when p_ok then motivo else left('Cancelamento recusado: ' || coalesce(p_cstat,'') || ' ' || coalesce(p_motivo,''), 500) end,
    updated_at = now()
  where id = p_nota
  returning empresa_id, pedido_id, numero into v;
  if not p_ok and v.empresa_id is not null then
    insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
    values (v.empresa_id, 'nota_fiscal_cancelar_recusado', 'Cancelamento da nota recusado',
            'A Sefaz recusou o cancelamento da NFC-e nº ' || v.numero || ': ' || coalesce(p_cstat,'') || ' ' ||
            coalesce(p_motivo,'') || '. Tente de novo em Finanças › Nota Fiscal ou fale com o contador.',
            'pedido', v.pedido_id);
  end if;
end $$;
