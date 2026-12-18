-- Aviso de pedido cancelado: a 99Food saía só "Pedido cancelado", sem dizer o
-- canal (o iFood já saía "— iFood"). Só acrescenta o caso '99food'.
CREATE OR REPLACE FUNCTION public.notificar_pedido_cancelado()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_preferencias jsonb;
  v_sufixo text;
  v_cliente_nome text;
  v_cliente_telefone text;
begin
  if NEW.status = 'cancelado' and OLD.status is distinct from 'cancelado' then
    select preferencias_notificacao into v_preferencias from empresas where id = NEW.empresa_id;

    if coalesce(v_preferencias ->> 'pedido_cancelado', 'true')::boolean then
      v_sufixo := case NEW.canal_venda
        when 'ifood' then ' — iFood'
        when '99food' then ' — 99Food'
        when 'site_proprio' then ' — Site'
        when 'whatsapp' then ' — WhatsApp'
        else ''
      end;

      if NEW.motivo_cancelamento_codigo = 'pagamento_recusado' then
        select nome, telefone into v_cliente_nome, v_cliente_telefone from clientes where id = NEW.cliente_id;

        insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
        values (
          NEW.empresa_id,
          'pedido_cancelado',
          'Pagamento recusado' || v_sufixo,
          'Pedido #' || NEW.numero_sequencial || ' (R$ ' || replace(to_char(coalesce(NEW.valor_total, 0), 'FM999990.00'), '.', ',') || '): '
            || 'o pagamento online foi recusado'
            || case when v_cliente_nome is not null then ' — ' || v_cliente_nome else '' end
            || case when v_cliente_telefone is not null and trim(v_cliente_telefone) <> '' then ' (' || v_cliente_telefone || ')' else '' end
            || '. Os itens voltaram pro carrinho do cliente; vale chamar pra ajudar a concluir.',
          'pedido',
          NEW.id
        );
      else
        insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
        values (
          NEW.empresa_id,
          'pedido_cancelado',
          'Pedido cancelado' || v_sufixo,
          'Pedido #' || NEW.numero_sequencial || ' foi cancelado' || v_sufixo ||
            case when NEW.motivo_cancelamento_descricao is not null and trim(NEW.motivo_cancelamento_descricao) <> ''
                 then ' — ' || NEW.motivo_cancelamento_descricao else '' end || '.',
          'pedido',
          NEW.id
        );
      end if;
    end if;
  end if;

  return NEW;
end;
$function$;
