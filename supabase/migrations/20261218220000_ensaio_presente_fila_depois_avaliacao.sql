-- 18/12 (Lucas, caso Thaiza): o presente (convite do ensaio grátis) saía NA HORA do "entregue",
-- junto com o "Chegou?" → ficava por cima do pedido de avaliação; e se o cliente ainda não tinha
-- escrito nas últimas 24 h (janela do WhatsApp fechada) o convite se perdia de vez.
-- Agora: o "entregue" só põe o pedido numa fila; a cada 5 min o robô manda o presente quando
--  - já passou 1 h da entrega;
--  - a janela está aberta (cliente escreveu há menos de 23 h);
--  - o "favorzinho" da avaliação foi respondido (ou ficou 1 h sem resposta) e a conversa está parada há 20 min;
--  - não está pausada / com atendente / com "Tive um problema" nesse pedido.
-- Quem conversa com a loja recebe, mesmo sem aceite de lembrete (a janela foi aberta pelo cliente).

create table if not exists public.ensaio_natal_presente_fila (
  pedido_id uuid primary key,
  empresa_id uuid not null,
  cliente_id uuid not null,
  telefone text not null,
  entregue_em timestamptz not null default now(),
  enviado_em timestamptz,
  descartado text,
  criado_em timestamptz not null default now()
);
alter table public.ensaio_natal_presente_fila enable row level security;

create or replace function public._ensaio_natal_convidar_pedido()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_tel text;
begin
  if new.status <> 'entregue' or old.status = 'entregue'
     or new.cliente_id is null or now() > '2026-12-23 23:59:59-03' then return new; end if;
  select regexp_replace(coalesce(telefone, ''), '\D', '', 'g') into v_tel from clientes where id = new.cliente_id;
  if length(coalesce(v_tel, '')) < 10 or v_tel ~ '^(55)?0?800' then return new; end if;
  if length(v_tel) in (10, 11) then v_tel := '55' || v_tel; end if;
  insert into ensaio_natal_presente_fila (pedido_id, empresa_id, cliente_id, telefone)
  values (new.id, new.empresa_id, new.cliente_id, v_tel) on conflict do nothing;
  return new;
exception when others then
  raise warning 'ensaio_natal presente fila: %', sqlerrm;
  return new;
end $function$;

create or replace function public.ensaio_natal_presente_processar()
 returns integer
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare f record; v_cv conversas%rowtype; v_n integer := 0;
begin
  if now() > '2026-12-23 23:59:59-03' then return 0; end if;
  -- só das 8h às 20h (horário de Brasília)
  if extract(hour from now() at time zone 'America/Sao_Paulo') not between 8 and 19 then return 0; end if;
  for f in select * from ensaio_natal_presente_fila
            where enviado_em is null and descartado is null and entregue_em <= now() - interval '1 hour'
            order by entregue_em for update skip locked loop
    if exists (select 1 from ensaio_natal where empresa_id = f.empresa_id and tipo = 'gratis'
                and right(telefone, 9) = right(f.telefone, 9)) then
      update ensaio_natal_presente_fila set descartado = 'ja_tem_ensaio' where pedido_id = f.pedido_id; continue;
    end if;
    if exists (select 1 from eventos_sistema where tipo_evento = 'pedido_entregue_resposta'
                and registro_id = f.pedido_id and dados->>'acao' = 'problema') then
      update ensaio_natal_presente_fila set descartado = 'teve_problema' where pedido_id = f.pedido_id; continue;
    end if;
    v_cv := null;
    select * into v_cv from conversas where empresa_id = f.empresa_id
       and right(regexp_replace(telefone, '\D', '', 'g'), 9) = right(f.telefone, 9)
     order by updated_at desc limit 1;
    continue when v_cv.id is null;
    continue when coalesce(v_cv.estado, '') = 'atendente';
    -- pausa por mensagem do Lucas pelo celular (12 h) segura o presente só por 1 h depois da última dele
    continue when (v_cv.contexto->>'robo_pausado_ate')::timestamptz > now()
      and exists (select 1 from mensagens where conversa_id = v_cv.id and direcao = 'outgoing'
                   and metadata->>'origem' = 'loja_celular' and created_at > now() - interval '1 hour');
    -- "favorzinho" sem resposta: espera no máximo 1 h ('ate' = pedido + 24 h); depois o presente vai assim mesmo,
    -- senão a janela de 24 h fecha e quem não responde a avaliação ficaria sem presente.
    continue when v_cv.contexto ? 'favor_avaliacao' and (v_cv.contexto->'favor_avaliacao'->>'ate')::timestamptz > now() + interval '23 hours';
    continue when not exists (select 1 from mensagens where conversa_id = v_cv.id and direcao = 'incoming'
                               and created_at > now() - interval '23 hours');
    continue when exists (select 1 from mensagens where conversa_id = v_cv.id and created_at > now() - interval '20 minutes');
    continue when exists (select 1 from whatsapp_envios_pendentes where conversa_id = v_cv.id and created_at > now() - interval '20 minutes');

    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, pedido_id, status)
    values (f.empresa_id, f.cliente_id, v_cv.id, f.telefone, f.pedido_id, 'convidado') on conflict do nothing;
    perform _ensaio_natal_enviar(f.empresa_id, v_cv.id, f.telefone, _ensaio_natal_convite());
    update ensaio_natal_presente_fila set enviado_em = now() where pedido_id = f.pedido_id;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $function$;

-- pedidos entregues hoje (18/12) que ficaram sem o presente entram na fila
insert into public.ensaio_natal_presente_fila (pedido_id, empresa_id, cliente_id, telefone, entregue_em)
select p.id, p.empresa_id, p.cliente_id,
       case when length(t.tel) in (10, 11) then '55' || t.tel else t.tel end, p.updated_at
  from pedidos p join clientes c on c.id = p.cliente_id
  cross join lateral (select regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g') tel) t
 where p.status = 'entregue' and p.updated_at > '2026-12-18 03:00+00'
   and length(t.tel) >= 10 and t.tel !~ '^(55)?0?800'
   and not exists (select 1 from ensaio_natal e where e.empresa_id = p.empresa_id and e.tipo = 'gratis'
                    and right(e.telefone, 9) = right(t.tel, 9))
on conflict do nothing;

select cron.schedule('ensaio-natal-presente', '*/5 * * * *', 'select public.ensaio_natal_presente_processar()');
