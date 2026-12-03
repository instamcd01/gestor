-- INARI (04/12): regras da atendente que eram da Delivery Pet viram configuração da loja
-- (robô jJ1pRnb7TQDgIajk, nó "Montar instruções").
--   whatsapp_plantao.atendente_regras (jsonb):
--     exemplos_tom       -> frases reais do dono no WhatsApp (estilo/tamanho das mensagens)
--     desconto_resposta  -> o que dizer quando o cliente pede desconto
--     regras_extras      -> regras próprias da loja (lista de frases), entram numa seção "REGRAS DESTA LOJA"
--   Indicação (valores do amigo/indicador) passa a vir de empresas.indicacao_* (antes: "R$ 10" fixo).
--   Parcelamento: o texto sai da tabela de juros da loja (antes: "a partir de 2x tem juros" fixo).
-- DP preenchida com o texto de hoje → instruções idênticas (comparado antes × depois).

insert into public._backup_funcoes (nome, def, em)
select 'whatsapp_atendente_preparar_antes_04_12_regras', pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc), now();

alter table public.whatsapp_plantao
  add column if not exists atendente_regras jsonb not null default '{}'::jsonb;

update public.whatsapp_plantao wp
   set atendente_regras = jsonb_build_object(
         'exemplos_tom', jsonb_build_array(
           'Qual seria a forma de pagamento?', 'Prazo de entrega de 40 a 60 minutos', 'Essa é mix de carne',
           'Continua o mesmo preço', 'Total R$41,31, qual seria a forma de pagamento?', 'Temos o artrotabs'),
         'desconto_resposta', 'Esse valor já é com desconto pra pagamento à vista ☺️')
  from public.empresas e
 where e.id = wp.empresa_id and e.catalogo_slug = 'delivery-pet' and wp.atendente_regras = '{}'::jsonb;

-- whatsapp_atendente_preparar: 2 chaves novas em "loja" (regras, indicacao), sem mexer no resto.
do $$
declare
  v_def text := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  v_ancora text := '''site'', v_site,';
  v_novo text;
begin
  if position('''regras'', coalesce((select wp.atendente_regras' in v_def) > 0 then
    return; -- já aplicado
  end if;
  if (length(v_def) - length(replace(v_def, v_ancora, ''))) / length(v_ancora) <> 1 then
    raise exception 'âncora não encontrada ou repetida em whatsapp_atendente_preparar';
  end if;
  v_novo := v_ancora || $n$
      'regras', coalesce((select wp.atendente_regras from public.whatsapp_plantao wp
                           where wp.empresa_id = v_cv.empresa_id limit 1), '{}'::jsonb),
      'indicacao', case when v_emp.indicacao_ativo then jsonb_build_object(
                     'valor_amigo', v_emp.indicacao_valor_amigo,
                     'valor_indicador', v_emp.indicacao_valor_indicador,
                     'pedido_minimo', v_emp.indicacao_pedido_minimo) end,$n$;
  execute replace(v_def, v_ancora, v_novo);
end $$;
