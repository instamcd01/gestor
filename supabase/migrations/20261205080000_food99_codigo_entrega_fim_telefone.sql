-- 99Food: o código de confirmação da entrega que a cliente vê no app são os 4 últimos dígitos
-- do celular dela (caso #1990, 05/12: cliente com 0470, celular ...0470; handover_code = 8905).
-- Passa a aceitar o fim do celular do cliente (gravado do pedido da 99) e continua aceitando o handover_code.

create or replace function public.notificar_codigo_confirmacao_marketplace()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_marketplace_order_id text;
  v_codigo_99 text;
  v_fim_fone text;
  v_digitado text;
begin
  if NEW.marketplace_id is null then return NEW; end if;

  if NEW.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595' then
    select nullif(trim(mp.codigo_retirada_exibicao), '') into v_codigo_99
      from marketplace_pedidos mp where mp.pedido_id = NEW.id limit 1;
    select right(d, 4) into v_fim_fone
      from (select regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g') d
              from clientes c where c.id = NEW.cliente_id and not _telefone_eh_placeholder(c.telefone)) x
     where length(d) >= 10;
    v_digitado := regexp_replace(coalesce(NEW.codigo_confirmacao_valor, ''), '\D', '', 'g');

    if v_digitado <> '' and (v_digitado = v_fim_fone or v_digitado = v_codigo_99) then
      update pedidos set codigo_confirmacao_status = 'valido', codigo_confirmacao_erro = null,
             status = case when status in ('pronto', 'saiu_para_entrega') then 'entregue' else status end
       where id = NEW.id;
    elsif v_codigo_99 is null and v_fim_fone is null then
      update pedidos set codigo_confirmacao_status = 'invalido',
             codigo_confirmacao_erro = 'Sem código da 99Food pra conferir neste pedido. Marque Entregue normalmente.'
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
  return NEW;
end;
$function$;
