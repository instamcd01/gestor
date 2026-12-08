-- 08/12 (Lucas aprovou): 2º aviso à loja, aviso de silêncio, comprovante do Pix no pedido, caixa com 3 comprimidos,
-- complemento concreto antes de fechar e lista diária das vendas que não fecharam. Nada aqui usa OpenAI.

insert into _backup_funcoes (nome, def, em)
select p.proname || '_08_12_vendedora_antes', pg_get_functiondef(p.oid), now() from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('_atendente_lembrete', 'whatsapp_atendente_salvar_transcricao');

-- 1) Segundo aviso: a atendente chamou a loja e 10 min depois ninguém escreveu pro cliente
create or replace function public.whatsapp_atendente_cobrar_loja()
returns integer language plpgsql security definer set search_path = public as $f$
declare r record; v_n int := 0; v_prod text; v_sug text; v_ult text;
begin
  for r in
    select cv.id, cv.empresa_id, cv.telefone, cv.contexto, coalesce(nullif(cl.nome, ''), cv.telefone) nome,
           (cv.contexto->>'chamou_dono_em')::timestamptz em
    from conversas cv left join clientes cl on cl.id = cv.cliente_id join empresas e on e.id = cv.empresa_id
    where cv.updated_at > now() - interval '3 hours'
      and cv.contexto->>'chamou_dono_motivo' = 'precisa_humano'
      and (cv.contexto->>'chamou_dono_em')::timestamptz between now() - interval '45 minutes' and now() - interval '10 minutes'
      and coalesce((cv.contexto->>'cobrou_loja_em')::timestamptz, '-infinity') < (cv.contexto->>'chamou_dono_em')::timestamptz
      and cv.telefone !~ '^55219000000'
      and coalesce(e.preferencias_notificacao->>'whatsapp_atendimento', 'true')::boolean
      and _loja_aberta_agora(cv.empresa_id)
      and _whatsapp_nao_atender(cv.empresa_id, cv.telefone) is null
      and not exists (select 1 from mensagens m where m.conversa_id = cv.id and m.direcao = 'outgoing'
                        and m.metadata->>'origem' in ('loja_celular', 'loja_orcamento') and m.created_at > (cv.contexto->>'chamou_dono_em')::timestamptz)
  loop
    v_sug := null;
    v_prod := substring(r.contexto->>'chamou_dono_resumo' from 'mas tem em estoque: (.*)\. Responda');
    if v_prod is not null then
      select 'Tenho sim! ' || _nome_curto(p.nome) || ' — ' || _brl(coalesce(nullif(p.preco_promocional, 0), p.preco)) || '. Quer que eu separe? ☺️' into v_sug
      from produtos p where p.empresa_id = r.empresa_id and p.nome = v_prod and p.ativo and p.deleted_at is null limit 1;
    end if;
    select left(regexp_replace(m.conteudo, '\s+', ' ', 'g'), 160) into v_ult from mensagens m
     where m.conversa_id = r.id and m.direcao = 'incoming' and m.tipo not in ('reaction', 'revoke', 'system') order by m.created_at desc limit 1;
    insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
    values (r.empresa_id, 'whatsapp_atendimento',
            'WhatsApp: ' || r.nome || ' espera há ' || floor(extract(epoch from now() - r.em) / 60)::int || ' min',
            left('Ninguém respondeu ainda. Última mensagem: "' || coalesce(v_ult, '') || '"'
                 || coalesce(E'\nResposta pronta: ' || v_sug, E'\nMotivo: ' || left(r.contexto->>'chamou_dono_resumo', 300)), 700),
            'conversa', r.id);
    update conversas set contexto = contexto || jsonb_build_object('cobrou_loja_em', now()) where id = r.id;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $f$;

-- 2) A atendente decidiu não responder (propaganda/fornecedor): a loja fica sabendo, 1x por dia por conversa
create or replace function public.whatsapp_atendente_avisar_silencio(p_mensagem_id uuid, p_saida text)
returns boolean language plpgsql security definer set search_path = public as $f$
declare v record;
begin
  if coalesce(p_saida, '') !~* '[\[{]\s*SIL[EÊ]NCIO\s*[\]}]' then return false; end if;
  select cv.id, cv.empresa_id, cv.telefone, m.conteudo, coalesce(nullif(cl.nome, ''), cv.telefone) nome, cv.contexto into v
  from mensagens m join conversas cv on cv.id = m.conversa_id left join clientes cl on cl.id = cv.cliente_id where m.id = p_mensagem_id;
  if not found or coalesce((v.contexto->>'silencio_em')::timestamptz, '-infinity') > now() - interval '24 hours' then return false; end if;
  insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
  values (v.empresa_id, 'whatsapp_atendimento',
          case when v.telefone like '55219000000%' then '[TESTE] ' else '' end || 'WhatsApp: parece propaganda — ' || v.nome,
          left('Tratei como propaganda ou fornecedor. Se for cliente, responda: "' || regexp_replace(coalesce(v.conteudo, ''), '\s+', ' ', 'g') || '"', 500), 'conversa', v.id);
  update conversas set contexto = coalesce(contexto, '{}'::jsonb) || jsonb_build_object('silencio_em', now()) where id = v.id;
  return true;
end $f$;

-- 3) Comprovante do Pix: guarda a leitura no pedido e avisa a loja se o valor bate. Nunca marca como pago.
-- Tabela própria: update em pedido entregue dispara métricas do cliente de novo.
create table if not exists public.pedido_comprovantes (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null, pedido_id uuid not null, mensagem_id uuid not null unique,
  valor numeric, bate boolean, leitura text, criado_em timestamptz not null default now());
create index if not exists pedido_comprovantes_pedido on public.pedido_comprovantes (pedido_id);
alter table public.pedido_comprovantes enable row level security;
revoke all on public.pedido_comprovantes from anon, authenticated;
create or replace function public._atendente_comprovante(p_mensagem_id uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare v record; v_p record; v_valor numeric; v_bate boolean;
begin
  if p_texto !~* 'tipo\s*=\s*comprovante' then return null; end if;
  select cv.id, cv.empresa_id, cv.cliente_id, cv.telefone, m.created_at em, coalesce(nullif(cl.nome, ''), cv.telefone) nome into v
  from mensagens m join conversas cv on cv.id = m.conversa_id left join clientes cl on cl.id = cv.cliente_id where m.id = p_mensagem_id;
  if v.cliente_id is null or not coalesce((select comprovante_pagamento_ativo from empresas where id = v.empresa_id), false) then return null; end if;
  v_valor := replace(replace(substring(p_texto from '(?i)valor[^0-9]{0,12}(\d{1,3}(?:\.\d{3})*,\d{2}|\d+,\d{2})'), '.', ''), ',', '.')::numeric;
  select p.id, p.numero_sequencial, p.valor_total, p.status_pagamento into v_p from pedidos p
   where p.empresa_id = v.empresa_id and p.cliente_id = v.cliente_id and p.tipo_pagamento = 'Pix' and p.status <> 'cancelado'
     and p.deleted_at is null and p.created_at between v.em - interval '2 days' and v.em + interval '1 day'
   order by (p.valor_total = v_valor) desc nulls last, p.created_at desc limit 1;
  if v_p.id is null then return jsonb_build_object('pedido', null, 'valor', v_valor); end if;
  v_bate := v_p.valor_total = v_valor;
  insert into pedido_comprovantes (empresa_id, pedido_id, mensagem_id, valor, bate, leitura)
  values (v.empresa_id, v_p.id, p_mensagem_id, v_valor, v_bate, left(p_texto, 500)) on conflict (mensagem_id) do nothing;
  if not found then return null; end if;
  insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo, entidade_id)
  values (v.empresa_id, 'whatsapp_atendimento',
          case when v.telefone like '55219000000%' then '[TESTE] ' else '' end || 'Comprovante do pedido #' || v_p.numero_sequencial || ' — ' || v.nome,
          case when v_valor is null then 'Não consegui ler o valor. O pedido é ' || _brl(v_p.valor_total) || '.'
               when v_bate then 'Valor bate com o pedido: ' || _brl(v_valor) || '.'
               else '⚠️ Comprovante de ' || _brl(v_valor) || ', mas o pedido é ' || _brl(v_p.valor_total) || '.' end
          || ' Confira no banco se o Pix entrou.', 'conversa', v.id);
  return jsonb_build_object('pedido', v_p.numero_sequencial, 'valor', v_valor, 'bate', v_bate);
end $f$;

create or replace function public.whatsapp_atendente_salvar_transcricao(p_mensagem_id uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_ok boolean;
begin
  if coalesce(trim(p_texto), '') = '' then return jsonb_build_object('ok', false); end if;
  update mensagens set transcricao = trim(p_texto),
    conteudo = case when tipo = 'image'
      then '[foto] ' || trim(p_texto)
           || coalesce(E'\nLegenda do cliente: ' || nullif(trim(metadata->'whatsapp'->'image'->>'caption'), ''), '')
      else '[áudio] ' || trim(p_texto) end
  where id = p_mensagem_id and tipo in ('audio', 'voice', 'image');
  v_ok := found;
  if v_ok and exists (select 1 from mensagens where id = p_mensagem_id and tipo = 'image') then
    begin perform _atendente_comprovante(p_mensagem_id, p_texto);
    exception when others then raise warning 'comprovante: %', sqlerrm; end;
  end if;
  return jsonb_build_object('ok', v_ok);
end $function$;

-- 4) Antipulgas de 1 comprimido na conversa -> oferece a caixa com 3 da mesma família e faixa de peso, 1x, com preço do banco
create or replace function public.whatsapp_atendente_oferta_caixa(p_mensagem_id uuid, p_saida text)
returns text language plpgsql stable security definer set search_path = public as $f$
declare v_cv record; v_l jsonb; v_nova boolean; v_t text; v_n int;
begin
  if coalesce(p_saida, '') = '' or p_saida ~* '(3 comprimidos|caixa com 3|caixinha|SIL[EÊ]NCIO|\[STATUS\])' then return null; end if;
  select cv.id, cv.contexto, m.conteudo into v_cv from mensagens m join conversas cv on cv.id = m.conversa_id where m.id = p_mensagem_id;
  v_l := v_cv.contexto->'ultima_lista';
  if v_l is null or v_cv.conteudo ~* '(s[oó] (1|um|uma)\M|apenas (1|um)\M)' then return null; end if;
  v_nova := v_l->>'mensagem_id' = p_mensagem_id::text;
  if not exists (select 1 from mensagens m where m.id::text = v_l->>'mensagem_id' and m.created_at > now() - interval '12 hours')
     or exists (select 1 from mensagens m where m.conversa_id = v_cv.id and m.direcao = 'outgoing' and m.created_at > now() - interval '12 hours'
                  and m.conteudo ~* '(3 comprimidos|caixa com 3)') then return null; end if;
  with un as (
    select p.id, coalesce(p.produto_pai_id, p.id) fam, p.empresa_id, coalesce(nullif(p.preco_promocional, 0), p.preco) preco
    from jsonb_array_elements(v_l->'itens') i join produtos p on p.id = (i->>'id')::uuid
    where p.tipo_produto ilike 'antipulgas%' and p.nome ~* 'comprimido' and p.nome !~* '3 comprimidos'
      and (position(_brl(coalesce(nullif(p.preco_promocional, 0), p.preco)) in p_saida) > 0 or (v_nova and p_saida ~* '[\[{]\s*LISTA'))
  ), cx as (
    select un.id uid, un.preco pu, c.id, coalesce(nullif(c.preco_promocional, 0), c.preco) pc
    from un join produtos c on coalesce(c.produto_pai_id, c.id) = un.fam and c.empresa_id = un.empresa_id and c.id <> un.id
    where c.nome ~* '3 comprimidos' and c.ativo and c.deleted_at is null and c.exibir_no_catalogo
      and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = c.id), 0) > 0
      and coalesce(nullif(c.preco_promocional, 0), c.preco) / 3 < un.preco
      and not exists (select 1 from jsonb_array_elements(v_l->'itens') i where i->>'id' = c.id::text)
  )
  select (select count(*) from un), 'A caixa com 3 comprimidos desse mesmo sai ' || _brl(cx.pc) || ' (' || _brl(round(cx.pc / 3, 2)) || ' cada) ☺️' into v_n, v_t from cx limit 1;
  return case when v_n = 1 then v_t end;
end $f$;

-- 5) Complemento: sem histórico pra lembrar, sugere UM produto de verdade que combina com o pedido (antes: "sachês, petiscos, antipulgas...")
do $mig$
declare v_def text := replace(pg_get_functiondef('public._atendente_lembrete'::regproc), E'\r', '');
  v_a text := $a$  else
    v_txt := 'Antes de fechar, pergunte UMA vez, leve, se ele precisa$a$; v_d text := $a$v_gato boolean; v_cao boolean;$a$;
begin
  if (length(v_def) - length(replace(v_def, v_a, ''))) / length(v_a) <> 1 or (length(v_def) - length(replace(v_def, v_d, ''))) / length(v_d) <> 1 then raise exception 'lembrete mudou'; end if;
  v_def := replace(v_def, v_d, v_d || ' v_c record;');
  v_def := replace(v_def, v_a, $b$  else
    -- 08/12: só pedido de ração/areia/sachê/petisco de uma espécie, sem remédio, sem dieta veterinária, sem filhote e sem alergia anotada
    select _nome_whatsapp(p.nome) nome, coalesce(nullif(p.preco_promocional, 0), p.preco) preco into v_c
    from (select min(a.especie) esp, array_agg(distinct a.tipo_produto) tipos from produtos a where a.id = any(coalesce(v_ids, '{}'))
          having count(*) > 0 and count(distinct a.especie) = 1 and min(a.especie) in ('Gatos', 'Cães')
             and bool_and(a.tipo_produto ~* '^(Ração|Areia|Granulado|Sachê|Petisco)')
             and not bool_or(a.nome ~* '(filhote|renal|urin|gastro|hipoalerg|hypoalerg|obes|diabet|hepat|veterin|vet\M|struvit)')) o
    join produtos p on p.empresa_id = v_emp and p.especie = o.esp and p.tipo_produto in ('Sachê', 'Petisco') and not (p.tipo_produto = any (o.tipos))
    where p.ativo and p.deleted_at is null and p.exibir_no_catalogo
      and p.nome !~* '(filhote|renal|urin|gastro|hipoalerg|hypoalerg|obes|diabet|hepat|veterin|\mvet\M|struvit|caixa|fardo|display)'
      and coalesce(nullif(p.preco_promocional, 0), p.preco) between 1 and 30
      and coalesce((select sum(e.quantidade_atual) from estoque e where e.produto_id = p.id), 0) >= 3
      and not exists (select 1 from pets pt where pt.cliente_id = v_cli and coalesce(trim(pt.alergias::text), '') not in ('', '{}', '[]', 'null'))
    order by (p.tipo_produto = case when o.esp = 'Gatos' then 'Sachê' else 'Petisco' end) desc, p.score_vendas desc nulls last limit 1;
    if v_c.nome is not null then
      return jsonb_build_object('itens', null, 'instrucao', 'Antes de fechar, pergunte UMA vez, leve, se ele precisa de algo mais e sugira SÓ este produto: '
        || v_c.nome || ' por ' || _brl(v_c.preco) || '. Ex.: "Precisa de algo mais? Tenho ' || v_c.nome || ' por ' || _brl(v_c.preco) || ' ☺️". Não liste categorias, não invente outro produto nem outro preço.');
    end if;
    v_txt := 'Antes de fechar, pergunte UMA vez, leve, se ele precisa$b$);
  execute v_def;
end $mig$;

-- 6) Vendas que não fecharam: quem recebeu preço (ou ouviu "não tenho") da atendente e não comprou, com o motivo provável
create table if not exists public.atendente_vendas_perdidas (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null, dia date not null,
  conversa_id uuid not null references conversas(id) on delete cascade,
  nome text, motivo text not null, detalhe text, vale_chamar boolean not null, criado_em timestamptz not null default now(),
  unique (empresa_id, dia, conversa_id));
alter table public.atendente_vendas_perdidas enable row level security;
revoke all on public.atendente_vendas_perdidas from anon, authenticated;

create or replace function public._atendente_vendas_perdidas(p_empresa uuid, p_dia date)
returns table (conversa_id uuid, nome text, motivo text, detalhe text, vale_chamar boolean)
language sql stable security definer set search_path = public as $f$
  with lim as (select (p_dia::timestamp at time zone 'America/Sao_Paulo') ini, ((p_dia + 1)::timestamp at time zone 'America/Sao_Paulo') fim),
  c as (
    select cv.id, cv.cliente_id, cv.contexto, coalesce(nullif(cl.nome, ''), cv.telefone) nome,
      string_agg(m.conteudo, E'\n' order by m.created_at) filter (where m.metadata->>'atendente' = 'true' and coalesce(m.metadata->>'retorno', '') <> 'true') rob,
      string_agg(m.conteudo, E'\n' order by m.created_at) filter (where m.direcao = 'incoming' and m.conteudo !~ '^\[foto\]') cli,
      max(m.created_at) filter (where m.metadata->>'origem' in ('loja_celular', 'loja_orcamento')) loja_em,
      bool_or(m.id::text = cv.contexto->'ultima_lista'->>'mensagem_id') lista
    from lim, conversas cv join mensagens m on m.conversa_id = cv.id left join clientes cl on cl.id = cv.cliente_id
    where cv.empresa_id = p_empresa and m.created_at >= lim.ini and m.created_at < lim.fim and cv.telefone !~ '^55219000000'
      and coalesce(m.metadata->>'origem', '') <> 'historico'
    group by cv.id, cl.nome)
  select c.id, c.nome, x.motivo,
    case when x.motivo = 'não tínhamos o produto' then left(substring(c.rob from '(?i)([^.!?\n]*n[aã]o (?:tenho|temos)[^.!?\n]*)'), 120)
         else left(regexp_replace(c.cli, '\s+', ' ', 'g'), 120) end,
    x.motivo not in ('fora da área de entrega', 'não tínhamos o produto')
  from lim, c cross join lateral (select case
      when c.rob ~* '(n[aã]o (estamos atendendo|entregamos|entrego|atendemos)|ainda n[aã]o (atend|entreg)|s[oó] entrego n)' then 'fora da área de entrega'
      when c.contexto->>'chamou_dono_motivo' = 'precisa_humano' and (c.contexto->>'chamou_dono_em')::timestamptz >= lim.ini
           and coalesce(c.loja_em, '-infinity') < (c.contexto->>'chamou_dono_em')::timestamptz then 'a loja não respondeu'
      when c.cli ~* '(\mcar[oa]\M|(achei|vi|encontrei|t[aá]|est[aá]) [^\n]{0,25}mais barat|desconto|salgad|n[aã]o tenho .*dinheiro)' then 'achou caro'
      when c.rob ~* 'n[aã]o (tenho|temos)' and c.rob !~ 'R\$\s?\d' and not coalesce(c.lista, false) then 'não tínhamos o produto'
      when c.cli ~* '(te (respondo|retorno|aviso|chamo|falo)|vou (pensar|perguntar|ver |falar com)|amanh[aã]|mais tarde|pr[oó]xima)' then 'disse que volta'
      else 'sumiu depois do preço' end motivo) x
  where c.cli is not null and (c.rob ~ 'R\$\s?\d' or coalesce(c.lista, false) or c.rob ~* '(n[aã]o (tenho|temos|estamos atendendo|entregamos))')
    and _whatsapp_nao_atender(p_empresa, (select telefone from conversas where id = c.id)) is null
    and not exists (select 1 from pedidos p where p.empresa_id = p_empresa and p.status <> 'cancelado' and p.created_at >= lim.ini - interval '12 hours'
                      and (p.cliente_id = c.cliente_id or p.cliente_id in (select k.id from clientes k, conversas cv where cv.id = c.id and k.empresa_id = p_empresa
                             and right(regexp_replace(coalesce(k.telefone, ''), '\D', '', 'g'), 8) = right(regexp_replace(cv.telefone, '\D', '', 'g'), 8))))
    and not exists (select 1 from conversas cv join entregadores e on e.empresa_id = cv.empresa_id and e.deleted_at is null
                      and right(regexp_replace(coalesce(e.telefone, ''), '\D', '', 'g'), 10) = right(regexp_replace(cv.telefone, '\D', '', 'g'), 10) where cv.id = c.id)
$f$;

create or replace function public.notificar_vendas_perdidas_atendente(p_dia date default null)
returns integer language plpgsql security definer set search_path = public as $f$
declare e record; v_dia date := coalesce(p_dia, (now() at time zone 'America/Sao_Paulo')::date - 1); v_txt text; v_tot int; v_vale int; v_n int := 0;
begin
  for e in select p.empresa_id from whatsapp_plantao p join empresas em on em.id = p.empresa_id
            where p.modo <> 'desligado' and coalesce(em.preferencias_notificacao->>'whatsapp_atendimento', 'true')::boolean loop
    if exists (select 1 from atendente_vendas_perdidas where empresa_id = e.empresa_id and dia = v_dia) then continue; end if;
    insert into atendente_vendas_perdidas (empresa_id, dia, conversa_id, nome, motivo, detalhe, vale_chamar)
    select e.empresa_id, v_dia, v.conversa_id, v.nome, v.motivo, v.detalhe, v.vale_chamar from _atendente_vendas_perdidas(e.empresa_id, v_dia) v;
    select count(*), count(*) filter (where vale_chamar) into v_tot, v_vale from atendente_vendas_perdidas where empresa_id = e.empresa_id and dia = v_dia;
    if v_tot = 0 then continue; end if;
    select string_agg(l, E'\n') into v_txt from (
      select (case when vale_chamar then '👉 ' else '• ' end) || nome || ': ' || motivo || case when motivo = 'não tínhamos o produto' then coalesce(' (' || detalhe || ')', '') else '' end l
      from atendente_vendas_perdidas where empresa_id = e.empresa_id and dia = v_dia order by vale_chamar desc, (motivo = 'a loja não respondeu') desc, nome limit 10) s;
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (e.empresa_id, 'whatsapp_atendimento', 'WhatsApp ' || to_char(v_dia, 'DD/MM') || ': ' || v_tot || ' não fecharam, ' || v_vale || ' vale chamar', left(v_txt, 900));
    v_n := v_n + 1;
  end loop;
  return v_n;
end $f$;

revoke all on function public.whatsapp_atendente_cobrar_loja() from public, anon, authenticated;
revoke all on function public.whatsapp_atendente_avisar_silencio(uuid, text) from public, anon, authenticated;
revoke all on function public._atendente_comprovante(uuid, text) from public, anon, authenticated;
revoke all on function public.whatsapp_atendente_oferta_caixa(uuid, text) from public, anon, authenticated;
revoke all on function public._atendente_vendas_perdidas(uuid, date) from public, anon, authenticated;
revoke all on function public.notificar_vendas_perdidas_atendente(date) from public, anon, authenticated;

select cron.schedule('atendente-cobrar-loja', '*/2 * * * *', 'select public.whatsapp_atendente_cobrar_loja()');
select cron.schedule('atendente-vendas-perdidas', '15 11 * * *', 'select public.notificar_vendas_perdidas_atendente()');
