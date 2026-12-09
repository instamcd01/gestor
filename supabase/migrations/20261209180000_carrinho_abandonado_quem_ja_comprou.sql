-- Carrinho abandonado (09/12, Lucas): o lembrete do carrinho também vai pra quem
-- já comprou na loja (pedido entregue), mesmo sem ter marcado o aceite no site.
-- Quem pediu pra parar (aceita_lembrete_whatsapp_em preenchido com aceite false)
-- continua fora. Promoções (Voltei, Natal, recompra) seguem só com aceite.
do $mig$
declare
  d text := pg_get_functiondef('public.campanhas_pendentes_envio_automatico'::regproc);
  v_old text := 'join clientes cl on cl.id = b.cliente_id and cl.aceita_lembrete_whatsapp';
  v_new text := 'join clientes cl on cl.id = b.cliente_id and (cl.aceita_lembrete_whatsapp'
    || ' or (b.origem_sistema = ''carrinho_abandonado'' and cl.aceita_lembrete_whatsapp_em is null'
    || ' and exists (select 1 from pedidos px where px.cliente_id = cl.id and px.status = ''entregue'')))';
begin
  if position(v_old in d) = 0 then
    raise exception 'trecho do aceite não encontrado em campanhas_pendentes_envio_automatico';
  end if;
  execute replace(d, v_old, v_new);
end
$mig$;

-- "Parar promoções" passa a valer também pra quem nunca marcou o aceite
-- (grava a data, e o carrinho abandonado deixa de ir pra ele).
create or replace function public.trg_mensagem_parar_promocoes()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_txt text := lower(trim(coalesce(new.conteudo, '')));
  v_tel text;
  v_emp uuid;
  v_n integer;
begin
  if new.direcao is distinct from 'incoming'
     or v_txt not in ('parar promoções', 'parar promocoes', 'parar promoção', 'parar promocao', 'parar') then
    return new;
  end if;
  select right(regexp_replace(coalesce(cv.telefone, ''), '\D', '', 'g'), 10), cv.empresa_id
    into v_tel, v_emp
  from conversas cv where cv.id = new.conversa_id;
  if length(coalesce(v_tel, '')) < 10 then
    return new;
  end if;
  update clientes c set aceita_lembrete_whatsapp = false, aceita_lembrete_whatsapp_em = now()
   where c.empresa_id = v_emp
     and (c.aceita_lembrete_whatsapp or c.aceita_lembrete_whatsapp_em is null)
     and (right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 10) = v_tel
          or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 10) = v_tel);
  get diagnostics v_n = row_count;
  insert into eventos_sistema (tipo_evento, tabela_origem, registro_id, dados)
  values ('whatsapp_parar_promocoes', 'mensagens', new.id,
          jsonb_build_object('empresa_id', v_emp, 'fim_telefone', right(v_tel, 4), 'clientes_desmarcados', v_n));
  return new;
end;
$$;
