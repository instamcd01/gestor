-- INARI (03/12): a atendente deixa de ter "Campo Grande" e a campanha
-- "Delivery Pet do Bairro" fixos nas instruções (robô jJ1pRnb7TQDgIajk).
-- Local = endereço fiscal da loja (bairro/município/UF; reserva: empresas).
-- Campanha = nome + período por loja em whatsapp_plantao; some sozinha depois do fim.
-- DP preenchida com os valores de hoje → texto das instruções idêntico.

alter table public.whatsapp_plantao
  add column if not exists campanha_nome text,
  add column if not exists campanha_inicio date,
  add column if not exists campanha_fim date;

update public.whatsapp_plantao wp
   set campanha_nome = 'Delivery Pet do Bairro', campanha_inicio = date '2026-11-23', campanha_fim = date '2026-12-20'
  from public.empresas e
 where e.id = wp.empresa_id and e.catalogo_slug = 'delivery-pet' and wp.campanha_nome is null;

-- whatsapp_atendente_preparar: 2 chaves novas em "loja" (local, campanha), sem mexer no resto.
do $$
declare
  v_def text := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  v_ancora text := '''site'', v_site,';
  v_novo text;
begin
  if position('''local'', (select jsonb_build_object(''bairro''' in v_def) > 0 then
    return; -- já aplicado
  end if;
  if (length(v_def) - length(replace(v_def, v_ancora, ''))) / length(v_ancora) <> 1 then
    raise exception 'âncora não encontrada ou repetida em whatsapp_atendente_preparar';
  end if;
  v_novo := v_ancora || $n$
      'local', (select jsonb_build_object(
                  'bairro', nullif(fc.bairro, ''),
                  'cidade', coalesce(nullif(fc.municipio, ''), nullif(v_emp.cidade, '')),
                  'uf', coalesce(nullif(fc.uf, ''), nullif(v_emp.estado, '')))
                from (select 1) x left join public.fiscal_config fc on fc.empresa_id = v_cv.empresa_id
                limit 1),
      'campanha', (select jsonb_build_object('nome', wp.campanha_nome,
                    'periodo', to_char(wp.campanha_inicio, 'DD/MM') || ' a ' || to_char(wp.campanha_fim, 'DD/MM'))
                   from public.whatsapp_plantao wp
                  where wp.empresa_id = v_cv.empresa_id and wp.campanha_nome is not null
                    and (wp.campanha_fim is null or wp.campanha_fim >= (now() at time zone 'America/Sao_Paulo')::date)
                  limit 1),$n$;
  execute replace(v_def, v_ancora, v_novo);
end $$;
