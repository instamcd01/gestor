-- Despesa recorrente: a cópia do mês seguinte passa a levar também a forma
-- de pagamento e as observações (antes só valor/categoria/vencimento).
CREATE OR REPLACE FUNCTION public.gerar_despesas_recorrentes()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_despesa record;
  v_ultimo_dia_mes integer;
  v_dia integer;
  v_nova_data date;
  v_nova_id uuid;
begin
  for v_despesa in
    select * from despesas
    where recorrente = true and deleted_at is null
      and date_trunc('month', data_vencimento) < date_trunc('month', current_date)
  loop
    v_ultimo_dia_mes := extract(day from (date_trunc('month', current_date) + interval '1 month - 1 day'))::integer;
    v_dia := least(coalesce(v_despesa.recorrencia_dia, extract(day from v_despesa.data_vencimento)::integer), v_ultimo_dia_mes);
    v_nova_data := make_date(extract(year from current_date)::integer, extract(month from current_date)::integer, v_dia);

    insert into despesas (
      empresa_id, fornecedor_id, descricao, categoria, valor, data_vencimento,
      status, criado_por, recorrente, recorrencia_dia, despesa_origem_id,
      metodo_pagamento, observacoes
    ) values (
      v_despesa.empresa_id, v_despesa.fornecedor_id, v_despesa.descricao, v_despesa.categoria, v_despesa.valor, v_nova_data,
      'pendente', v_despesa.criado_por, true, v_despesa.recorrencia_dia, v_despesa.id,
      v_despesa.metodo_pagamento, v_despesa.observacoes
    ) returning id into v_nova_id;

    update despesas set recorrente = false where id = v_despesa.id;
  end loop;
end;
$function$;
