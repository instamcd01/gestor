-- 99Food: confirmar a entrega digitando o código, igual ao iFood (pedido do Lucas, 04/12).
-- A 99 não tem API de "validar código" (a página handover_page_url é pra entregador sem sistema),
-- mas manda o handover_code no pedido (marketplace_pedidos.codigo_retirada_exibicao) e tem a API
-- /v1/order/order/delivered, que o robô marketplace-status-sync-back já chama quando o pedido vira
-- 'entregue'. Então: confere o código aqui e, se o pedido já está pronto/saiu, marca entregue.

create or replace function public.notificar_codigo_confirmacao_marketplace()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_marketplace_order_id text;
  v_codigo_99 text;
begin
  if NEW.codigo_confirmacao_valor is not null
     and NEW.codigo_confirmacao_valor is distinct from OLD.codigo_confirmacao_valor
     and NEW.marketplace_id is not null then

    if NEW.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' then
      select nullif(trim(mp.codigo_retirada_exibicao), '') into v_codigo_99
        from marketplace_pedidos mp where mp.pedido_id = NEW.id limit 1;
      if v_codigo_99 is null then
        update pedidos set codigo_confirmacao_status = 'invalido',
               codigo_confirmacao_erro = 'A 99Food não mandou código pra este pedido. Marque Entregue normalmente.'
         where id = NEW.id;
      elsif trim(NEW.codigo_confirmacao_valor) = v_codigo_99 then
        update pedidos set codigo_confirmacao_status = 'valido', codigo_confirmacao_erro = null,
               status = case when status in ('pronto', 'saiu_para_entrega') then 'entregue' else status end
         where id = NEW.id;
      else
        update pedidos set codigo_confirmacao_status = 'invalido',
               codigo_confirmacao_erro = 'Código não confere com o da 99Food. Confira com o cliente.'
         where id = NEW.id;
      end if;
      return NEW;
    end if;

    select mp.marketplace_order_id into v_marketplace_order_id
      from marketplace_pedidos mp where mp.pedido_id = NEW.id limit 1;
    if v_marketplace_order_id is not null then
      perform public.chamar_n8n_com_reenvio(
        'https://n8n.lukz.com.br/webhook/codigo-confirmacao',
        jsonb_build_object(
          'pedido_id', NEW.id, 'empresa_id', NEW.empresa_id, 'marketplace_id', NEW.marketplace_id,
          'marketplace_order_id', v_marketplace_order_id,
          'tipo_entrega_marketplace', NEW.tipo_entrega_marketplace,
          'codigo', NEW.codigo_confirmacao_valor),
        'codigo_confirmacao', NEW.id);
    end if;
  end if;
  return NEW;
end;
$function$;
