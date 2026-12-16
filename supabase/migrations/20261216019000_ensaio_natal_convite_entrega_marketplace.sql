-- Ensaio de Natal: o convite automático depois da entrega passa a valer também pra pedidos do iFood/99 (pedido do Lucas, 16/12).
-- Mesma regra de antes: só sai se o cliente escreveu pra loja no WhatsApp nas últimas 23 h (mensagem dentro da janela,
-- sem custo e sem usar número da plataforma pra propaganda). No iFood/99 não exige aceita_lembrete_whatsapp, porque o
-- cliente ter escrito pra loja já é o contato dele; número 0800 de máscara fica fora.
create or replace function public._ensaio_natal_convidar_pedido()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_tel text; v_cv conversas%rowtype; v_aceita boolean; v_mkt boolean;
begin
  if new.status <> 'entregue' or old.status = 'entregue'
     or new.cliente_id is null or now() > '2026-12-23 23:59:59-03' then return new; end if;
  v_mkt := coalesce(new.origem_tipo, '') = 'marketplace';
  select regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), coalesce(aceita_lembrete_whatsapp, false)
    into v_tel, v_aceita from clientes where id = new.cliente_id;
  if (not v_aceita and not v_mkt) or length(v_tel) < 10 or v_tel ~ '^(55)?0?800' then return new; end if;
  if length(v_tel) = 11 then v_tel := '55' || v_tel; end if;
  if exists (select 1 from ensaio_natal where empresa_id = new.empresa_id and tipo = 'gratis' and right(telefone, 9) = right(v_tel, 9)) then
    return new;
  end if;
  select * into v_cv from conversas where empresa_id = new.empresa_id and right(regexp_replace(telefone, '\D', '', 'g'), 9) = right(v_tel, 9)
   order by updated_at desc limit 1;
  if v_cv.id is null or not exists (select 1 from mensagens where conversa_id = v_cv.id and direcao = 'incoming'
                                     and created_at > now() - interval '23 hours') then
    return new;
  end if;
  insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, pedido_id, status)
  values (new.empresa_id, new.cliente_id, v_cv.id, v_tel, new.id, 'convidado') on conflict do nothing;
  perform _ensaio_natal_enviar(new.empresa_id, v_cv.id, v_tel, _ensaio_natal_convite());
  return new;
exception when others then
  raise warning 'ensaio_natal convite: %', sqlerrm;
  return new;
end $function$;
