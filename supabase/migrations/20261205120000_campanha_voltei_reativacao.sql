-- Campanha "Voltei" (05/12, Lucas aprovou): reativar clientes parados pelo WhatsApp com R$ 10.
-- 1) cupons.apenas_inativo_dias: cupom só vale pra quem não compra direto com a loja há N dias
--    (cliente ativo não usa). Confere por cliente_id e pelos 9 últimos dígitos do telefone OU do
--    telefone_kyte (cliente antigo do Kyte que criou conta nova no site).
-- 2) Cupom VOLTEI (R$ 10 fixo, mín. R$ 89, 1 por cliente, até 31/12, parado há 45+ dias).
-- 3) Campanha 'reativacao_voltei' (modelo voltei_v1) usando a fila que já existe
--    (campanhas_pendentes_envio_automatico → n8n 5KnFu697UuatkvmI). Nasce DESLIGADA.
-- 4) voltei_adicionar_lote(): todo dia (seg–sáb 10h) põe o próximo lote na lista, os melhores
--    primeiro, com 20% de grupo de controle (não recebe; mede se a mensagem trouxe venda de verdade).
-- 5) "Parar promoções" (botão do modelo) desmarca o aceite do cliente na hora.

alter table public.cupons add column if not exists apenas_inativo_dias integer;
comment on column public.cupons.apenas_inativo_dias is
  'Se preenchido, o cupom só vale pra quem não tem pedido direto com a loja (site, app, WhatsApp, balcão, Kyte) nos últimos N dias.';

-- validar_cupom: acrescenta a regra logo antes do limite de usos (resto igual).
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.validar_cupom(uuid,text,uuid,numeric,jsonb)'::regprocedure);
  if position('apenas_inativo_dias' in d) > 0 then
    return; -- já aplicado
  end if;
  d := replace(d, $a$  if v_cupom.uso_maximo is not null and v_cupom.usos >= v_cupom.uso_maximo then$a$,
$b$  -- Cupom de volta (ex.: VOLTEI): só pra quem está parado há N dias.
  if v_cupom.apenas_inativo_dias is not null then
    if p_cliente_id is null then
      return query select false, 'Entre na sua conta pra usar esse cupom'::text, null::uuid, 0::numeric, null::uuid;
      return;
    end if;
    select right(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), 9) into v_telefone
    from clientes where id = p_cliente_id;
    if exists (
      select 1 from pedidos pe
      join clientes c on c.id = pe.cliente_id
      where pe.empresa_id = p_empresa_id
        and pe.created_at < now()
        and pe.created_at > now() - make_interval(days => v_cupom.apenas_inativo_dias)
        and pe.deleted_at is null
        and coalesce(pe.origem_tipo, '') <> 'marketplace'
        and pe.status not in ('cancelado', 'aguardando_pagamento')
        and (pe.cliente_id = p_cliente_id
             or (length(coalesce(v_telefone, '')) = 9
                 and c.empresa_id = p_empresa_id
                 and (right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 9) = v_telefone
                      or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 9) = v_telefone)))
    ) then
      return query select false, 'Esse cupom é pra quem estava com saudade da gente 💙 Como você pediu há pouco tempo, ele não vale agora.'::text, null::uuid, 0::numeric, null::uuid;
      return;
    end if;
  end if;

  if v_cupom.uso_maximo is not null and v_cupom.usos >= v_cupom.uso_maximo then$b$);
  if position('apenas_inativo_dias' in d) = 0 then
    raise exception 'validar_cupom: ponto de inserção não encontrado';
  end if;
  execute d;
end
$do$;

-- Cupom VOLTEI (Delivery Pet)
insert into public.cupons (empresa_id, codigo, descricao, tipo_desconto, valor, valor_minimo_pedido,
  uso_maximo_por_cliente, escopo_tipo, ativo, origem, data_expiracao, apenas_primeiro_pedido, apenas_inativo_dias)
select '3bce0e24-2868-49f3-a9dd-eed921ffc8e4', 'VOLTEI',
  'Campanha Voltei — reativação pelo WhatsApp (parado há 45+ dias)', 'fixo', 10, 89,
  1, 'pedido', true, 'manual', '2026-12-31 23:59:59', false, 45
where not exists (select 1 from public.cupons where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and lower(codigo) = 'voltei');

-- Campanha (nasce desligada; liga depois da aprovação do modelo voltei_v1)
insert into public.campanhas_ativacao (empresa_id, nome, descricao, cupom_id, origem_sistema, modelo_whatsapp,
  envio_automatico, envio_atraso_minutos, mensagem_padrao)
select '3bce0e24-2868-49f3-a9dd-eed921ffc8e4', 'Voltei — R$ 10 pra quem está parado',
  'Clientes sem pedido há 45+ dias, com WhatsApp e aceite. Lote diário seg–sáb 10h (melhores primeiro), 20% de grupo de controle. Cupom VOLTEI até 31/12.',
  (select id from public.cupons where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and codigo = 'VOLTEI'),
  'reativacao_voltei', 'voltei_v1', false, 0,
  E'Oi, {nome}! Aqui é da Delivery Pet 🐾\n\nFaz um tempinho que a gente não entrega nada aí pro seu pet e bateu saudade! Separamos *R$ 10 de desconto* pra sua volta, em pedidos a partir de R$ 89.\n\nÉ só pedir pelo site com o cupom *VOLTEI*, válido até 31/12. Se preferir, responde aqui que a gente monta o pedido pra você 😊'
where not exists (select 1 from public.campanhas_ativacao where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and origem_sistema = 'reativacao_voltei');

-- Lote diário
create or replace function public.voltei_adicionar_lote(p_empresa_id uuid, p_qtd integer default 30)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_camp uuid;
  v_n integer;
begin
  select id into v_camp from campanhas_ativacao
   where empresa_id = p_empresa_id and origem_sistema = 'reativacao_voltei'
     and deleted_at is null and envio_automatico;
  if v_camp is null then
    return 0; -- campanha desligada: não enche a lista
  end if;

  with ped as (
    select p.cliente_id, max(p.created_at) as ultimo, count(*) as n, sum(p.valor_total) as gasto
    from pedidos p
    where p.empresa_id = p_empresa_id and p.deleted_at is null and p.cliente_id is not null
      and coalesce(p.status, '') not in ('cancelado', 'aguardando_pagamento')
    group by p.cliente_id
  ), cand as (
    select c.id as cliente_id, c.nome, ped.ultimo, ped.n, ped.gasto,
      case when regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g') ~ '^(55)?[1-9]\d9\d{8}$'
             then regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g')
           when regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g') ~ '^(55)?[1-9]\d9\d{8}$'
             then regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g')
      end as tel
    from clientes c
    join ped on ped.cliente_id = c.id
    where c.empresa_id = p_empresa_id and c.deleted_at is null and c.aceita_lembrete_whatsapp
      and ped.ultimo < now() - interval '45 days'
  ), ok as (
    select cand.*, case when length(tel) = 11 then '55' || tel else tel end as tel55
    from cand
    where tel is not null and tel !~ '9000000'
      and public._whatsapp_nao_atender(p_empresa_id, tel) is null
      and not exists (select 1 from campanha_contatos cc where cc.campanha_id = v_camp and cc.cliente_id = cand.cliente_id)
      and not exists (select 1 from campanha_contatos cc
                       where cc.empresa_id = p_empresa_id and cc.cliente_id = cand.cliente_id
                         and cc.enviado_em > now() - interval '30 days')
  )
  insert into campanha_contatos (campanha_id, empresa_id, telefone, nome_whatsapp, origem, cliente_id,
    valor_referencia, perfil, prioridade_ordenacao, grupo_controle)
  select v_camp, p_empresa_id, tel55, nome, 'voltei', cliente_id, round(gasto, 2),
    case when n >= 3 then 'fiel' else 'ocasional' end,
    row_number() over (order by (n >= 3) desc, (ultimo > now() - interval '180 days') desc, gasto desc),
    random() < 0.2
  from ok
  order by (n >= 3) desc, (ultimo > now() - interval '180 days') desc, gasto desc
  limit greatest(p_qtd, 0);

  get diagnostics v_n = row_count;
  return v_n;
end;
$function$;

revoke all on function public.voltei_adicionar_lote(uuid, integer) from public, anon, authenticated;

-- Texto gravado na conversa (pra atendente IA saber o que foi enviado e responder sobre o VOLTEI)
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.campanhas_pendentes_envio_automatico(integer)'::regprocedure);
  if position('voltei_v1' in d) > 0 then
    return;
  end if;
  d := replace(d, $a$        else '[modelo ' || b.modelo_whatsapp$a$,
$b$        when 'voltei_v1' then 'Oi, ' || primeiro_nome || E'! Aqui é da Delivery Pet 🐾\n\nFaz um tempinho que a gente não entrega nada aí pro seu pet e bateu saudade! Separamos *R$ 10 de desconto* pra sua volta, em pedidos a partir de R$ 89.\n\nÉ só pedir pelo site com o cupom *VOLTEI*, válido até 31/12. Se preferir, responde aqui que a gente monta o pedido pra você 😊'
        else '[modelo ' || b.modelo_whatsapp$b$);
  if position('voltei_v1' in d) = 0 then
    raise exception 'fila: ponto de inserção não encontrado';
  end if;
  execute d;
end
$do$;

-- "Parar promoções": mensagem recebida que é só isso desmarca o aceite (todas as fichas com o mesmo celular)
create or replace function public.trg_mensagem_parar_promocoes()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_txt text := lower(trim(coalesce(new.conteudo, '')));
  v_tel text;
  v_emp uuid;
  v_n integer;
begin
  if new.direcao is distinct from 'incoming'
     or v_txt not in ('parar promoções', 'parar promocoes', 'parar promoção', 'parar promocao') then
    return new;
  end if;
  select right(regexp_replace(coalesce(cv.telefone, ''), '\D', '', 'g'), 10), cv.empresa_id
    into v_tel, v_emp
  from conversas cv where cv.id = new.conversa_id;
  if length(coalesce(v_tel, '')) < 10 then
    return new;
  end if;
  update clientes c set aceita_lembrete_whatsapp = false, aceita_lembrete_whatsapp_em = now()
   where c.empresa_id = v_emp and c.aceita_lembrete_whatsapp
     and (right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 10) = v_tel
          or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 10) = v_tel);
  get diagnostics v_n = row_count;
  insert into eventos_sistema (tipo_evento, tabela_origem, registro_id, dados)
  values ('whatsapp_parar_promocoes', 'mensagens', new.id,
          jsonb_build_object('empresa_id', v_emp, 'fim_telefone', right(v_tel, 4), 'clientes_desmarcados', v_n));
  return new;
end;
$function$;

drop trigger if exists trg_mensagem_parar_promocoes on public.mensagens;
create trigger trg_mensagem_parar_promocoes
  after insert on public.mensagens
  for each row execute function public.trg_mensagem_parar_promocoes();

-- Lote diário seg–sáb 10h (13h UTC)
select cron.unschedule('voltei-lote-diario') where exists (select 1 from cron.job where jobname = 'voltei-lote-diario');
select cron.schedule('voltei-lote-diario', '0 13 * * 1-6',
  $$select public.voltei_adicionar_lote('3bce0e24-2868-49f3-a9dd-eed921ffc8e4', 30)$$);
