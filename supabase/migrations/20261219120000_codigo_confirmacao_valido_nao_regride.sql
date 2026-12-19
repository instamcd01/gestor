-- Confirmação por código (19/12).
-- 1) iFood: quando o n8n demora, o banco reenvia o código; o 1º envio já confirmou e o
--    reenvio volta "ORDER_ALREADY_CONFIRMED", e o n8n gravava 'invalido' por cima
--    (9 pedidos de 16/12). Pedido já confirmado no iFood = código válido.
--    E um 'valido' nunca volta pra 'invalido' com o mesmo código (só uma nova digitação,
--    que passa por 'pendente', pode mudar o resultado).
-- 2) iFood: erro "Confirmation code is invalid" vinha como JSON cru; vira frase.
-- 3) 99Food: quando a 99 esconde o celular do cliente (telefone placeholder x99-...),
--    não dá pra conferir o código (o fim do celular). A mensagem agora diz isso em vez de
--    "não confere" (caso de 12/12, código 3138).

create or replace function public.ajustar_resultado_codigo_confirmacao()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  if NEW.codigo_confirmacao_status = 'invalido' then
    if coalesce(NEW.codigo_confirmacao_erro, '') ilike '%ORDER_ALREADY_CONFIRMED%'
       or (OLD.codigo_confirmacao_status = 'valido'
           and NEW.codigo_confirmacao_valor is not distinct from OLD.codigo_confirmacao_valor) then
      NEW.codigo_confirmacao_status := 'valido';
      NEW.codigo_confirmacao_erro := null;
    elsif coalesce(NEW.codigo_confirmacao_erro, '') ilike '%Confirmation code is invalid%' then
      NEW.codigo_confirmacao_erro := 'Código não confere com o do iFood. Confira com o cliente ou o entregador e digite de novo.';
    end if;
  end if;
  return NEW;
end;
$function$;

drop trigger if exists trg_ajustar_resultado_codigo_confirmacao on public.pedidos;
create trigger trg_ajustar_resultado_codigo_confirmacao
  before update of codigo_confirmacao_status, codigo_confirmacao_erro on public.pedidos
  for each row
  when (new.codigo_confirmacao_status = 'invalido')
  execute function public.ajustar_resultado_codigo_confirmacao();

-- 99Food: mensagem quando não há celular pra conferir.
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
    elsif v_fim_fone is null then
      update pedidos set codigo_confirmacao_status = 'invalido',
             codigo_confirmacao_erro = 'A 99Food escondeu o celular deste cliente, então não dá pra conferir o código aqui. '
               || 'Se o entregador confirmou a entrega, marque Entregue normalmente.'
       where id = NEW.id;
    else
      update pedidos set codigo_confirmacao_status = 'invalido',
             codigo_confirmacao_erro = 'Código não confere com o da 99Food (são os 4 últimos dígitos do celular do cliente). Confira com o cliente.'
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

-- 4) Código que fica 'pendente' (o n8n recebeu e não gravou resposta) não pode ficar
--    "Validando…" pra sempre no app: depois de 10 min vira 'invalido' com aviso pra digitar de novo.
create or replace function public.expirar_codigo_confirmacao_pendente()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare n int;
begin
  update public.pedidos
     set codigo_confirmacao_status = 'invalido',
         codigo_confirmacao_erro = 'O iFood não respondeu à confirmação do código. Digite de novo.'
   where codigo_confirmacao_status = 'pendente'
     and updated_at < now() - interval '10 minutes'
     and updated_at > now() - interval '1 day';
  get diagnostics n = row_count;
  return n;
end;
$function$;

select cron.schedule('reenviar-chamadas-n8n', '* * * * *',
  'select public.reenviar_chamadas_n8n_falhas(); select public.expirar_codigo_confirmacao_pendente();');

-- Os 7 presos de 23/11 a 09/12 (antes da correção de 05/12), todos já entregues:
-- sem resposta conhecida, voltam pra "sem confirmação" (não inventa válido nem inválido).
update public.pedidos
   set codigo_confirmacao_status = null
 where codigo_confirmacao_status = 'pendente'
   and updated_at < now() - interval '1 day';

-- Limpeza: pedidos que ficaram 'invalido' com "já confirmado" (o update dispara o ajuste acima).
update public.pedidos
   set codigo_confirmacao_status = 'invalido'
 where codigo_confirmacao_status = 'invalido'
   and codigo_confirmacao_erro ilike '%ORDER_ALREADY_CONFIRMED%';

-- Traduz o JSON cru dos inválidos antigos.
update public.pedidos
   set codigo_confirmacao_erro = 'Código não confere com o do iFood. Confira com o cliente ou o entregador e digite de novo.'
 where codigo_confirmacao_status = 'invalido'
   and codigo_confirmacao_erro ilike '%Confirmation code is invalid%';
