-- INARI / módulo WhatsApp (03/12): o que era fixo da Delivery Pet no n8n vira configuração por loja.
--
-- 1) empresa_whatsapp.modelos_aprovados: modelos de mensagem (templates) aprovados na conta de
--    WhatsApp (WABA) do número da loja. O robô de status (n8n TTHVpSMQEBvobBY9) tinha a lista fixa
--    V2_APROVADOS = ['146565271871000'] (número da DP). Agora lê daqui. Loja que conectou o número mas
--    ainda não tem os modelos manda o aviso pelo número da plataforma (Central), que tem os
--    pedido_status_* — antes ela tentaria usar modelos inexistentes na conta dela e o aviso falharia.
--    A Delivery Pet nasce com exatamente os modelos que o robô já envia pelo número dela.
--
-- 2) whatsapp_central_loja_do_cliente(telefone): quando um cliente responde ao número da Central
--    (que não lê respostas), o robô t6zxvHy2u7O3JvzK respondia SEMPRE com o WhatsApp da Delivery Pet
--    (empresa fixa). Agora acha a loja do cliente pelo telefone: loja com WhatsApp cadastrado onde ele
--    comprou por último (ou, sem compra, onde tem cadastro mais recente). Sem loja → texto genérico.

alter table public.empresa_whatsapp
  add column if not exists modelos_aprovados text[] not null default '{}';

comment on column public.empresa_whatsapp.modelos_aprovados is
  'Modelos (templates) aprovados na WABA deste número. O robô de status só usa o número da loja pros modelos listados aqui; senão manda pela Central.';

update public.empresa_whatsapp
   set modelos_aprovados = array[
     'pedido_recebido_v2', 'pedido_pronto_retirada_v2', 'pedido_saiu_entrega_v2',
     'pedido_saiu_entrega_pagar_v2', 'pedido_entregue_confirmar_v2', 'pedido_cancelado_cliente_v2',
     'pedido_cancelado_sistema_v2', 'pedido_status_cancelado', 'pedido_status_preparando'
   ]
 where phone_number_id = '146565271871000'
   and modelos_aprovados = '{}';

create or replace function public.whatsapp_central_loja_do_cliente(p_telefone text)
returns table (loja text, whatsapp_loja text)
language sql
stable
security definer
set search_path = public
as $$
  with tel as (
    select right(regexp_replace(coalesce(p_telefone, ''), '\D', '', 'g'), 11) as t
  ),
  candidatos as (
    select e.nome::text as loja,
           regexp_replace(e.whatsapp_catalogo, '\D', '', 'g') as whatsapp_loja,
           (select max(p.created_at) from pedidos p where p.cliente_id = c.id) as ultima_compra,
           c.created_at as cadastro
      from clientes c
      join empresas e on e.id = c.empresa_id
      cross join tel
     where length(tel.t) >= 10
       and c.deleted_at is null
       and right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 11) = tel.t
       and length(regexp_replace(coalesce(e.whatsapp_catalogo, ''), '\D', '', 'g')) >= 10
  )
  select loja, whatsapp_loja
    from candidatos
   order by ultima_compra desc nulls last, cadastro desc
   limit 1
$$;

revoke all on function public.whatsapp_central_loja_do_cliente(text) from public, anon, authenticated;
