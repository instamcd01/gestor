-- 99Food: mesmas mensagens de WhatsApp que o cliente do iFood recebe, sem precisar pedir o
-- número no chat (a 99 manda o celular real em receive_address.phone; ver 20261205040000).
--  * "saiu para entrega" (modelo pedido_saiu_entrega_v2, já aprovado) quando o pedido vira saiu_para_entrega
--  * "recebido + localização" (modelo pedido_localizacao_v1) quando o pedido vira preparando —
--    só envia depois que o modelo estiver em empresas.whatsapp_modelos_ativos (aprovação da Meta)
--  * convite APP10 depois da entrega: o convite já valia pra marketplace, mas só olhava
--    whatsapp_informado (iFood); agora usa também o telefone real do cadastro.
-- Envio: o mesmo robô do n8n (5KnFu697UuatkvmI) que lê campanhas_pendentes_envio_automatico
-- e registra em campanha_registrar_envio_automatico.

-- telefone de WhatsApp de um cliente de marketplace: o que ele informou (chat do iFood) ou o
-- telefone do cadastro quando não é placeholder (0800 do iFood, virtual 0+DDD da 99)
create or replace function public._telefone_cliente_marketplace(p_whatsapp_informado text, p_telefone text)
 returns text
 language sql
 immutable
 set search_path to 'public'
as $$
  select coalesce(
    nullif(regexp_replace(coalesce(p_whatsapp_informado, ''), '\D', '', 'g'), ''),
    case when not _telefone_eh_placeholder(p_telefone) then _telefone_whatsapp(p_telefone) end,
    '')
$$;

create table if not exists public.food99_whatsapp_envios (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references empresas(id),
  pedido_id uuid not null references pedidos(id) on delete cascade,
  tipo text not null check (tipo in ('recebido', 'saiu')),
  criado_em timestamptz not null default now(),
  whatsapp_enviado_em timestamptz,
  whatsapp_tentativas int not null default 0,
  whatsapp_erro text,
  unique (pedido_id, tipo)
);
alter table public.food99_whatsapp_envios enable row level security;
-- sem policy: só as funções security definer (robô) leem/escrevem
create index if not exists food99_whatsapp_envios_fila on public.food99_whatsapp_envios (criado_em)
  where whatsapp_enviado_em is null;

create or replace function public.food99_whatsapp_enfileirar()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $$
begin
  if coalesce(current_setting('app.correcao_pedido', true), '') = '1'
     or coalesce(current_setting('app.sem_aviso_cliente', true), '') = '1' then
    return new;
  end if;
  if new.status is distinct from old.status
     and new.status in ('preparando', 'saiu_para_entrega')
     and new.marketplace_id is not null
     and exists (select 1 from marketplaces m where m.id = new.marketplace_id and m.modulo_slug = '99food') then
    insert into food99_whatsapp_envios (empresa_id, pedido_id, tipo)
    values (new.empresa_id, new.id, case new.status when 'preparando' then 'recebido' else 'saiu' end)
    on conflict (pedido_id, tipo) do nothing;
  end if;
  return new;
end;
$$;
revoke execute on function public.food99_whatsapp_enfileirar() from public, anon, authenticated;

drop trigger if exists trg_food99_whatsapp_enfileirar on public.pedidos;
create trigger trg_food99_whatsapp_enfileirar
  after update of status on public.pedidos
  for each row execute function public.food99_whatsapp_enfileirar();

-- campanhas_pendentes_envio_automatico: convite com telefone real + 2 filas da 99
do $mig$
declare
  d text := pg_get_functiondef('public.campanhas_pendentes_envio_automatico'::regproc);
  a text;
begin
  a := $a$else regexp_replace(coalesce(cl.whatsapp_informado, ''), '\D', '', 'g') end as tel$a$;
  if position(a in d) = 0 then raise exception 'trecho do convite não encontrado'; end if;
  d := replace(d, a, $b$else _telefone_cliente_marketplace(cl.whatsapp_informado, cl.telefone) end as tel$b$);

  a := $a$  select x_id, x_emp, x_pn, x_tel, x_mod, x_comp, x_txt from ($a$;
  if position(a in d) = 0 then raise exception 'select final não encontrado'; end if;
  d := replace(d, a, $b$,
  food99_base as (
    select s.id, s.empresa_id, s.pedido_id, s.tipo, s.criado_em, ew.phone_number_id, e.nome as loja,
      e.whatsapp_modelos_ativos as modelos,
      _telefone_cliente_marketplace(cl.whatsapp_informado, cl.telefone) as tel,
      coalesce((select mp.numero_exibicao from marketplace_pedidos mp
                 where mp.pedido_id = p.id and mp.numero_exibicao is not null
                 order by mp.created_at desc limit 1), p.numero_sequencial::text) as num
    from food99_whatsapp_envios s
    join pedidos p on p.id = s.pedido_id and p.status <> 'cancelado' and p.deleted_at is null
    join clientes cl on cl.id = p.cliente_id and cl.deleted_at is null
    join empresas e on e.id = s.empresa_id
    join empresa_whatsapp ew on ew.empresa_id = s.empresa_id and ew.status = 'conectado'
    where s.whatsapp_enviado_em is null and s.whatsapp_tentativas < 3
      and s.criado_em > now() - interval '90 minutes'
      and coalesce(p.tipo_entrega_marketplace, 'DELIVERY') <> 'TAKEOUT'
  ),
  food99_envios as (
    select f.id, f.empresa_id, f.phone_number_id, f.tel, 'pedido_saiu_entrega_v2'::text,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', f.num)))),
      'Seu pedido #' || f.num || ' saiu para entrega 🛵',
      f.criado_em
    from food99_base f
    where f.tipo = 'saiu' and length(f.tel) >= 12
      and public._whatsapp_nao_atender(f.empresa_id, f.tel) is null
    union all
    select f.id, f.empresa_id, f.phone_number_id, f.tel, 'pedido_localizacao_v1'::text,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', f.loja),
        jsonb_build_object('type', 'text', 'text', f.num)))),
      'Oi! Aqui é da ' || f.loja || ' 🐾 Recebemos o seu pedido #' || f.num
        || ' e ele já está sendo separado. Pra agilizar a entrega, manda a sua localização aqui 📍 (clipe > Localização > Localização atual). Assim o entregador vai direto, sem precisar procurar.',
      f.criado_em
    from food99_base f
    where f.tipo = 'recebido' and length(f.tel) >= 12
      and 'pedido_localizacao_v1' = any(f.modelos)
      and f.criado_em > now() - interval '60 minutes'
      and not exists (select 1 from food99_whatsapp_envios s2 where s2.pedido_id = f.pedido_id and s2.tipo = 'saiu')
      and public._whatsapp_nao_atender(f.empresa_id, f.tel) is null
  )
  select x_id, x_emp, x_pn, x_tel, x_mod, x_comp, x_txt from ($b$);

  a := $a$    union all select * from ifood_localizacao$a$;
  if position(a in d) = 0 then raise exception 'union final não encontrado'; end if;
  d := replace(d, a, a || E'\n    union all select * from food99_envios');
  execute d;
end
$mig$;

-- campanha_registrar_envio_automatico: telefone real no convite + registrar a fila da 99
do $mig$
declare
  d text := pg_get_functiondef('public.campanha_registrar_envio_automatico'::regproc);
  a text;
begin
  a := $a$else regexp_replace(coalesce(c.whatsapp_informado, ''), '\D', '', 'g') end, c.id into v_empresa, v_tel, v_cliente$a$;
  if position(a in d) = 0 then raise exception 'trecho do convite não encontrado'; end if;
  d := replace(d, a, $b$else _telefone_cliente_marketplace(c.whatsapp_informado, c.telefone) end, c.id into v_empresa, v_tel, v_cliente$b$);

  a := $a$          if not found then return; end if;$a$;
  if position(a in d) = 0 then raise exception 'trecho do iFood não encontrado'; end if;
  d := replace(d, a, $b$          if not found then
            select f.empresa_id, _telefone_cliente_marketplace(cl.whatsapp_informado, cl.telefone) into v_empresa, v_tel
              from food99_whatsapp_envios f
              join pedidos p on p.id = f.pedido_id
              join clientes cl on cl.id = p.cliente_id
             where f.id = p_contato_id;
            if not found then return; end if;
            if p_ok then
              update food99_whatsapp_envios set whatsapp_enviado_em = now(), whatsapp_erro = null where id = p_contato_id;
            else
              update food99_whatsapp_envios set whatsapp_tentativas = whatsapp_tentativas + 1, whatsapp_erro = left(p_erro, 500) where id = p_contato_id;
            end if;
          else
          if p_ok then
            update ifood_chat_envios set whatsapp_enviado_em = now(), whatsapp_erro = null where id = p_contato_id;
          else
            update ifood_chat_envios set whatsapp_tentativas = whatsapp_tentativas + 1, whatsapp_erro = left(p_erro, 500) where id = p_contato_id;
          end if;
          end if;$b$);
  -- o bloco do iFood que vinha depois do "return" agora está dentro do else acima: remove o original
  a := $a$          end if;
          if p_ok then
            update ifood_chat_envios set whatsapp_enviado_em = now(), whatsapp_erro = null where id = p_contato_id;
          else
            update ifood_chat_envios set whatsapp_tentativas = whatsapp_tentativas + 1, whatsapp_erro = left(p_erro, 500) where id = p_contato_id;
          end if;
        end if;$a$;
  if position(a in d) = 0 then raise exception 'bloco original do iFood não encontrado'; end if;
  d := replace(d, a, $b$          end if;
        end if;$b$);
  execute d;
end
$mig$;
