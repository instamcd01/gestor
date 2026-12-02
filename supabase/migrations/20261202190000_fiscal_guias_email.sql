-- 02/12/2026 — Guias do contador chegam por e-mail e entram sozinhas no Gestor.
-- O inari-fiscal lê a caixa do Gmail da loja (mesma conta/senha de app do SMTP), extrai o texto dos
-- PDFs (DAS, DARF do INSS do pró-labore, extrato do PGDAS) e chama fiscal_registrar_guia.
-- DAS → fiscal_apuracao_mes.das_valor + despesa a pagar (categoria "Imposto do mês (DAS)", fora da soma).
-- DARF INSS (cód. 1099) → atualiza a despesa recorrente "INSS do pró-labore" do mês (ou cria).
-- PGDAS → receita declarada de cada mês (base do RBT12 da estimativa).
-- Agendador: pg_cron de hora em hora (8h–21h) chama /guias/buscar.

alter table public.fiscal_apuracao_mes alter column receita_declarada drop not null;
alter table public.fiscal_apuracao_mes add column if not exists das_despesa_id uuid references despesas(id) on delete set null;

alter table public.fiscal_config add column if not exists guias_email_remetentes text[];
comment on column public.fiscal_config.guias_email_remetentes is 'Quem pode mandar guia por e-mail (endereço ou domínio). Vazio = domínio do contador_email.';

create table if not exists public.fiscal_guias (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references empresas(id) on delete cascade,
  tipo text not null check (tipo in ('das', 'inss_pro_labore', 'darf', 'pgdas')),
  competencia date,
  valor numeric(12,2),
  vencimento date,
  numero_documento text,
  linha_digitavel text,
  despesa_id uuid references despesas(id) on delete set null,
  arquivo_hash text,
  arquivo_nome text,
  email_de text,
  email_assunto text,
  email_data timestamptz,
  dados jsonb,
  resultado text,
  created_at timestamptz not null default now()
);
create unique index if not exists fiscal_guias_doc on public.fiscal_guias (empresa_id, numero_documento) where numero_documento is not null;
create unique index if not exists fiscal_guias_hash on public.fiscal_guias (empresa_id, arquivo_hash) where arquivo_hash is not null;
alter table public.fiscal_guias enable row level security;
drop policy if exists fiscal_guias_leitura on public.fiscal_guias;
create policy fiscal_guias_leitura on public.fiscal_guias for select using (empresa_id = get_empresa_id());

-- E-mails já lidos (pra não baixar de novo a cada hora).
create table if not exists public.fiscal_email_lidos (
  caixa text not null,
  uidvalidity bigint not null,
  uid bigint not null,
  resultado text,
  created_at timestamptz not null default now(),
  primary key (caixa, uidvalidity, uid)
);
alter table public.fiscal_email_lidos enable row level security;

-- Guias de 11/2026 já lançadas à mão (02/12) — marca pra não duplicar se o e-mail chegar depois.
insert into public.fiscal_guias (empresa_id, tipo, competencia, valor, vencimento, numero_documento, despesa_id, resultado)
select '3bce0e24-2868-49f3-a9dd-eed921ffc8e4', 'das', '2026-11-01', 1101.42, '2026-12-21', '07.20.26336.3618854-1',
       (select id from despesas where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and descricao = 'DAS Simples Nacional — competência 11/2026' and deleted_at is null limit 1),
       'lançada à mão 02/12'
where exists (select 1 from empresas where id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4')
on conflict do nothing;
insert into public.fiscal_guias (empresa_id, tipo, competencia, valor, vencimento, numero_documento, despesa_id, resultado)
select '3bce0e24-2868-49f3-a9dd-eed921ffc8e4', 'inss_pro_labore', '2026-11-01', 178.31, '2026-12-18', '07.16.26335.2570320-4',
       (select id from despesas where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and descricao = 'INSS do pró-labore (11%)' and deleted_at is null and data_vencimento between '2026-12-01' and '2026-12-31' limit 1),
       'lançada à mão 02/12'
where exists (select 1 from empresas where id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4')
on conflict do nothing;
update public.fiscal_apuracao_mes a set das_despesa_id = g.despesa_id
  from public.fiscal_guias g
 where g.empresa_id = a.empresa_id and g.tipo = 'das' and g.competencia = a.competencia and a.das_despesa_id is null;

-- Config pro leitor: lojas com fiscal ativo, CNPJ e quem pode mandar guia.
create or replace function public.fiscal_guias_config()
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'empresa_id', c.empresa_id, 'cnpj', c.cnpj,
    'remetentes', coalesce(nullif(c.guias_email_remetentes, '{}'),
                           case when c.contador_email like '%@%' then array[split_part(c.contador_email, '@', 2)] else '{}'::text[] end))), '[]'::jsonb)
  from fiscal_config c where c.cnpj is not null;
$$;

create or replace function public.fiscal_email_ja_lidos(p_caixa text, p_uidvalidity bigint, p_uids bigint[])
returns bigint[] language sql stable security definer set search_path to 'public' as $$
  select coalesce(array_agg(uid), '{}') from fiscal_email_lidos
   where caixa = p_caixa and uidvalidity = p_uidvalidity and uid = any(p_uids);
$$;

create or replace function public.fiscal_email_marcar_lido(p_caixa text, p_uidvalidity bigint, p_uid bigint, p_resultado text)
returns void language sql security definer set search_path to 'public' as $$
  insert into fiscal_email_lidos (caixa, uidvalidity, uid, resultado) values (p_caixa, p_uidvalidity, p_uid, p_resultado)
  on conflict (caixa, uidvalidity, uid) do update set resultado = excluded.resultado;
$$;

-- Registra uma guia lida do PDF. p: {tipo, competencia 'YYYY-MM-01', valor, vencimento, numero, linha_digitavel,
-- denominacao, meses:[{mes, receita}], receita_mes, das_total} ; p_email: {de, assunto, data, arquivo, hash}
create or replace function public.fiscal_registrar_guia(p_cnpj text, p jsonb, p_email jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  v_emp uuid;
  v_tipo text := p->>'tipo';
  v_comp date := nullif(p->>'competencia', '')::date;
  v_valor numeric := nullif(p->>'valor', '')::numeric;
  v_venc date := nullif(p->>'vencimento', '')::date;
  v_num text := nullif(p->>'numero', '');
  v_linha text := nullif(p->>'linha_digitavel', '');
  v_hash text := nullif(p_email->>'hash', '');
  v_desp uuid;
  v_orig uuid;
  v_rotulo text;
  v_estim numeric;
  v_msg text;
  m jsonb;
begin
  select empresa_id into v_emp from fiscal_config where cnpj = regexp_replace(p_cnpj, '\D', '', 'g');
  if v_emp is null then return jsonb_build_object('ok', false, 'erro', 'cnpj_desconhecido'); end if;
  if v_hash is not null and exists (select 1 from fiscal_guias where empresa_id = v_emp and arquivo_hash = v_hash) then
    return jsonb_build_object('ok', true, 'acao', 'arquivo_ja_lido');
  end if;
  if v_num is not null and exists (select 1 from fiscal_guias where empresa_id = v_emp and numero_documento = v_num) then
    return jsonb_build_object('ok', true, 'acao', 'guia_ja_registrada');
  end if;
  v_rotulo := to_char(v_comp, 'MM/YYYY');

  if v_tipo = 'pgdas' then
    for m in select * from jsonb_array_elements(coalesce(p->'meses', '[]'::jsonb)) loop
      insert into fiscal_apuracao_mes (empresa_id, competencia, receita_declarada, observacoes)
      values (v_emp, (m->>'mes')::date, (m->>'receita')::numeric, 'extrato PGDAS ' || v_rotulo || ' (e-mail)')
      on conflict (empresa_id, competencia) do update set receita_declarada = excluded.receita_declarada, updated_at = now();
    end loop;
    if v_comp is not null and p ? 'receita_mes' then
      insert into fiscal_apuracao_mes (empresa_id, competencia, receita_declarada, das_valor, observacoes)
      values (v_emp, v_comp, (p->>'receita_mes')::numeric, nullif(p->>'das_total', '')::numeric, 'extrato PGDAS (e-mail)')
      on conflict (empresa_id, competencia) do update
        set receita_declarada = excluded.receita_declarada,
            das_valor = coalesce(fiscal_apuracao_mes.das_valor, excluded.das_valor), updated_at = now();
    end if;
    insert into fiscal_guias (empresa_id, tipo, competencia, valor, arquivo_hash, arquivo_nome, email_de, email_assunto, email_data, dados, resultado)
    values (v_emp, 'pgdas', v_comp, nullif(p->>'receita_mes', '')::numeric, v_hash, p_email->>'arquivo', p_email->>'de', p_email->>'assunto',
            nullif(p_email->>'data', '')::timestamptz, p, 'receita declarada gravada');
    return jsonb_build_object('ok', true, 'acao', 'pgdas', 'competencia', v_rotulo);
  end if;

  if v_valor is null or v_valor <= 0 or v_venc is null then
    return jsonb_build_object('ok', false, 'erro', 'guia_sem_valor_ou_vencimento');
  end if;

  if v_tipo = 'das' then
    insert into despesas (empresa_id, descricao, categoria, valor, data_vencimento, status, codigo_barras_boleto, origem_lancamento, observacoes)
    values (v_emp, 'DAS Simples Nacional — competência ' || v_rotulo, 'Imposto do mês (DAS)', v_valor, v_venc, 'pendente', v_linha, 'importado',
            'Guia nº ' || coalesce(v_num, '?') || ' recebida por e-mail do contador. Fica fora da soma de custos (o imposto já sai em cada venda).')
    returning id into v_desp;
    insert into fiscal_apuracao_mes (empresa_id, competencia, das_valor, das_despesa_id, observacoes)
    values (v_emp, v_comp, v_valor, v_desp, 'DAS recebido por e-mail')
    on conflict (empresa_id, competencia) do update set das_valor = excluded.das_valor, das_despesa_id = excluded.das_despesa_id, updated_at = now();
    begin
      v_estim := (fiscal_estimativa_das(v_emp, v_comp)->>'das_estimado')::numeric;
    exception when others then v_estim := null;
    end;
    v_msg := 'DAS de ' || v_rotulo || ': R$ ' || replace(to_char(v_valor, 'FM999990.00'), '.', ',') || ', vence ' || to_char(v_venc, 'DD/MM') || '.'
          || case when v_estim is not null and abs(v_valor - v_estim) > greatest(20, v_estim * 0.05)
                  then ' Atenção: a estimativa pelas vendas era R$ ' || replace(to_char(v_estim, 'FM999990.00'), '.', ',') || '.' else '' end
          || ' Já está em Despesas com o código de barras.';
  elsif v_tipo = 'inss_pro_labore' then
    select id into v_desp from despesas
     where empresa_id = v_emp and deleted_at is null and descricao ilike 'INSS do pró-labore%'
       and date_trunc('month', data_vencimento) = date_trunc('month', v_venc)
     order by (status = 'pendente') desc limit 1;
    if v_desp is not null then
      update despesas set valor = case when status = 'pendente' then v_valor else valor end,
             data_vencimento = case when status = 'pendente' then v_venc else data_vencimento end,
             codigo_barras_boleto = coalesce(v_linha, codigo_barras_boleto), updated_at = now()
       where id = v_desp;
    else
      -- Continua a corrente da recorrente (senão o gerar_despesas_recorrentes criaria outra no dia 1).
      select id into v_orig from despesas
       where empresa_id = v_emp and deleted_at is null and recorrente and descricao ilike 'INSS do pró-labore%' and data_vencimento < v_venc
       order by data_vencimento desc limit 1;
      insert into despesas (empresa_id, descricao, categoria, valor, data_vencimento, status, codigo_barras_boleto, origem_lancamento, observacoes,
                            recorrente, recorrencia_dia, despesa_origem_id)
      values (v_emp, 'INSS do pró-labore (11%)', 'Impostos', v_valor, v_venc, 'pendente', v_linha, 'importado',
              'DARF nº ' || coalesce(v_num, '?') || ' (competência ' || v_rotulo || ') recebido por e-mail do contador.',
              v_orig is not null, (select recorrencia_dia from despesas where id = v_orig), v_orig)
      returning id into v_desp;
      if v_orig is not null then
        update despesas set recorrente = false where id = v_orig;
      end if;
    end if;
    v_msg := 'INSS do pró-labore de ' || v_rotulo || ': R$ ' || replace(to_char(v_valor, 'FM999990.00'), '.', ',') || ', vence ' || to_char(v_venc, 'DD/MM') || '.';
  else
    v_tipo := 'darf';
    insert into despesas (empresa_id, descricao, categoria, valor, data_vencimento, status, codigo_barras_boleto, origem_lancamento, observacoes)
    values (v_emp, 'DARF ' || coalesce(nullif(p->>'denominacao', ''), 'Receita Federal') || coalesce(' — ' || v_rotulo, ''), 'Impostos', v_valor, v_venc,
            'pendente', v_linha, 'importado', 'DARF nº ' || coalesce(v_num, '?') || ' recebido por e-mail do contador.')
    returning id into v_desp;
    v_msg := 'Guia da Receita (' || coalesce(nullif(p->>'denominacao', ''), 'DARF') || '): R$ ' || replace(to_char(v_valor, 'FM999990.00'), '.', ',') || ', vence ' || to_char(v_venc, 'DD/MM') || '.';
  end if;

  insert into fiscal_guias (empresa_id, tipo, competencia, valor, vencimento, numero_documento, linha_digitavel, despesa_id,
                            arquivo_hash, arquivo_nome, email_de, email_assunto, email_data, dados, resultado)
  values (v_emp, v_tipo, v_comp, v_valor, v_venc, v_num, v_linha, v_desp, v_hash, p_email->>'arquivo', p_email->>'de',
          p_email->>'assunto', nullif(p_email->>'data', '')::timestamptz, p, 'despesa ' || v_desp);
  insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
  values (v_emp, 'guia_imposto', 'Guia do contador chegou', v_msg, 'despesa', v_desp);
  return jsonb_build_object('ok', true, 'acao', v_tipo, 'despesa_id', v_desp, 'mensagem', v_msg);
end $$;

revoke all on function public.fiscal_guias_config() from public, anon, authenticated;
revoke all on function public.fiscal_email_ja_lidos(text, bigint, bigint[]) from public, anon, authenticated;
revoke all on function public.fiscal_email_marcar_lido(text, bigint, bigint, text) from public, anon, authenticated;
revoke all on function public.fiscal_registrar_guia(text, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.fiscal_guias_config() to service_role;
grant execute on function public.fiscal_email_ja_lidos(text, bigint, bigint[]) to service_role;
grant execute on function public.fiscal_email_marcar_lido(text, bigint, bigint, text) to service_role;
grant execute on function public.fiscal_registrar_guia(text, jsonb, jsonb) to service_role;

-- Pago? vem da despesa ligada (quando ele marca como paga em Despesas).
create or replace function public.fiscal_das_pago_em(p_empresa uuid, p_comp date)
returns date language sql stable security definer set search_path to 'public' as $$
  select coalesce(a.das_pago_em, d.data_pagamento)
    from fiscal_apuracao_mes a left join despesas d on d.id = a.das_despesa_id and d.status = 'pago' and d.deleted_at is null
   where a.empresa_id = p_empresa and a.competencia = p_comp;
$$;

-- Agendador: de hora em hora, das 8h às 21h (horário de Brasília = 11–00 UTC).
create or replace function public.fiscal_guias_disparar()
returns void language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_url text; v_tok text;
begin
  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'inari_fiscal_url';
  select decrypted_secret into v_tok from vault.decrypted_secrets where name = 'inari_fiscal_token';
  if v_url is null or v_tok is null then return; end if;
  perform net.http_post(url := rtrim(v_url, '/') || '/guias/buscar', body := '{}'::jsonb,
    headers := jsonb_build_object('Authorization', 'Bearer ' || v_tok, 'Content-Type', 'application/json'), timeout_milliseconds := 120000);
end $$;
revoke all on function public.fiscal_guias_disparar() from public, anon, authenticated;

-- Estimativa passa a ler o "pago" da despesa ligada à guia.
do $$
declare v text;
begin
  v := pg_get_functiondef('public.fiscal_estimativa_das(uuid, date)'::regprocedure);
  v := replace(v, '''das_pago_em'', v_ap.das_pago_em,', '''das_pago_em'', fiscal_das_pago_em(p_empresa, v_mes),');
  v := replace(v, '''receita_declarada'', v_ap.receita_declarada,', '''receita_declarada'', v_ap.receita_declarada,
    ''inss_guia'', (select jsonb_build_object(''valor'', g.valor, ''vencimento'', g.vencimento, ''pago'', d.status = ''pago'')
                     from fiscal_guias g left join despesas d on d.id = g.despesa_id
                    where g.empresa_id = p_empresa and g.tipo = ''inss_pro_labore'' and g.competencia = v_mes
                    order by g.created_at desc limit 1),');
  execute v;
end $$;

-- Agendador (aplicado à parte em 02/12): minuto 7 de cada hora, 8h–21h de Brasília.
select cron.schedule('fiscal-guias-email', '7 0,11-23 * * *', 'select public.fiscal_guias_disparar()');
