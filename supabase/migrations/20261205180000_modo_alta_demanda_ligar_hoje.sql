-- Botão "Ligar modo feriado hoje" (ex.: dia de chuva forte).
-- Aplica no site/WhatsApp os mesmos ajustes do perfil FERIADO (prazo, taxa,
-- mínimo do frete grátis) a partir de agora até a meia-noite. Desligar antes
-- usa cancelar_ajustes_alta_demanda(hoje), que já existia.
create or replace function public.ligar_modo_alta_demanda_hoje(p_motivo text default 'chuva')
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_emp uuid := public.get_empresa_id();
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_perfil jsonb;
  it jsonb;
  n int := 0;
  v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  if v_emp is null then raise exception 'Sem loja'; end if;
  if public.get_papel() not in ('dono','gerente') then raise exception 'Só dono ou gerente pode mudar as configurações da loja'; end if;
  if exists (select 1 from ajustes_temporarios where empresa_id = v_emp and data = v_hoje and canal = 'proprios' and status in ('agendado','ativo')) then
    raise exception 'O modo já está ligado hoje.';
  end if;

  select coalesce(ajustes_site_alta_demanda->'feriado', '{"prazo":30,"frete_gratis":20,"taxa_ate3km":1,"taxa_acima3km":2}'::jsonb)
    into v_perfil from empresas where id = v_emp;

  for it in select * from jsonb_array_elements(public._itens_ajuste_site(v_emp, v_perfil)) loop
    insert into ajustes_temporarios (empresa_id, data, canal, tipo, alvo_id, alvo_nome, valor_novo, inicio, fim, criado_por, detalhe)
    values (v_emp, v_hoje, 'proprios', it->>'tipo', (it->>'alvo_id')::uuid, it->>'alvo_nome', it->'para',
            now(), ((v_hoje + 1)::timestamp) at time zone 'America/Sao_Paulo', auth.uid(),
            'manual: ' || coalesce(v_motivo, 'alta demanda'));
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'Nada pra ajustar: confira as faixas de entrega e os valores do perfil Feriado.'; end if;

  perform public.processar_ajustes_temporarios();
  return jsonb_build_object('ok', true, 'ajustes', n);
end $function$;

revoke all on function public.ligar_modo_alta_demanda_hoje(text) from public, anon;
grant execute on function public.ligar_modo_alta_demanda_hoje(text) to authenticated;
