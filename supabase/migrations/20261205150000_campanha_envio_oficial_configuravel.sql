-- Campanha pelo WhatsApp oficial, configurável por campanha (Natal 2026, Lucas 05/12: "opção A, configurável").
-- Antes: a fila (campanhas_pendentes_envio_automatico → n8n 5KnFu697UuatkvmI) só mandava modelos com
-- {{1}} = primeiro nome e só pra contato que entrou na lista há < 24 h com o envio automático ligado.
-- Agora cada campanha configura:
--   modelo_imagem_url  cabeçalho de IMAGEM do modelo ({nome} vira o primeiro nome do cliente, já codificado pra URL)
--   modelo_variaveis   o que vai em {{1}}, {{2}}...: nome | produto_ultimo_pedido | loja
--   modelo_texto       texto gravado na conversa (pra atendente IA saber o que foi enviado); aceita {nome} {produto} {loja}
-- E o Gestor libera um lote na hora (botão "Enviar pelo WhatsApp oficial"): campanha_liberar_envio_oficial()
-- marca envio_liberado_em nos próximos N contatos (por prioridade), separa o grupo de controle e a fila manda
-- das 8h às 20h. Não depende do envio automático estar ligado.
-- produto_ultimo_pedido: item de maior valor do último pedido do cliente que TEM estoque no sistema; sem
-- produto em estoque o contato não recebe (nunca oferecer o que não temos).

alter table public.campanhas_ativacao
  add column if not exists modelo_imagem_url text,
  add column if not exists modelo_variaveis text[] not null default '{nome}',
  add column if not exists modelo_texto text;

alter table public.campanhas_ativacao drop constraint if exists campanhas_modelo_variaveis_validas;
alter table public.campanhas_ativacao add constraint campanhas_modelo_variaveis_validas
  check (modelo_variaveis <@ array['nome', 'produto_ultimo_pedido', 'loja']::text[]);
alter table public.campanhas_ativacao drop constraint if exists campanhas_modelo_imagem_https;
alter table public.campanhas_ativacao add constraint campanhas_modelo_imagem_https
  check (modelo_imagem_url is null or modelo_imagem_url ~ '^https://');

comment on column public.campanhas_ativacao.modelo_imagem_url is
  'Cabeçalho de imagem do modelo de WhatsApp. {nome} = primeiro nome do cliente (codificado). Null = modelo sem imagem.';
comment on column public.campanhas_ativacao.modelo_variaveis is
  'Variáveis do corpo do modelo, em ordem ({{1}}, {{2}}...): nome | produto_ultimo_pedido | loja.';
comment on column public.campanhas_ativacao.modelo_texto is
  'Texto do modelo gravado na conversa depois do envio. Aceita {nome}, {produto}, {loja}.';

alter table public.campanha_contatos add column if not exists envio_liberado_em timestamptz;
comment on column public.campanha_contatos.envio_liberado_em is
  'Quando o Gestor liberou o envio pelo WhatsApp oficial (botão). A fila manda em até 24 h, das 8h às 20h.';

-- Primeiro nome codificado pra URL (mesma regra do convite APP10)
create or replace function public._url_codificar(p text)
returns text
language sql
immutable
as $function$
  select coalesce(string_agg(case when t.ch ~ '^[A-Za-z0-9]$' then t.ch
    else regexp_replace(upper(encode(convert_to(t.ch, 'UTF8'), 'hex')), '(..)', '%\1', 'g') end, '' order by t.i), '')
  from regexp_split_to_table(coalesce(p, ''), '') with ordinality t(ch, i)
$function$;

-- Item de maior valor do último pedido do cliente, só se tiver estoque (granel olha o estoque do pai)
create or replace function public._campanha_produto_ultimo_pedido(p_cliente_id uuid)
returns text
language sql
stable
security definer
set search_path to 'public'
as $function$
  select left(btrim(regexp_replace(regexp_replace(pr.nome, '\s+[–-]\s+[^–-]+$', ''), '\s+', ' ', 'g')), 80)
  from (select p.id from pedidos p
         where p.cliente_id = p_cliente_id and p.deleted_at is null
           and coalesce(p.status, '') not in ('cancelado', 'aguardando_pagamento')
         order by p.created_at desc limit 1) ult
  join itens_pedido ip on ip.pedido_id = ult.id
  join produtos pr on pr.id = ip.produto_id and pr.ativo and pr.deleted_at is null
  where (select coalesce(sum(e.quantidade_atual - coalesce(e.quantidade_reservada, 0)), 0)
           from estoque e where e.produto_id = coalesce(pr.fracionado_de_id, pr.id)) > 0
  order by ip.subtotal desc nulls last
  limit 1
$function$;
revoke all on function public._campanha_produto_ultimo_pedido(uuid) from public, anon, authenticated;

-- Componentes do modelo (cabeçalho de imagem + variáveis do corpo)
create or replace function public._campanha_componentes(p_empresa_id uuid, p_imagem_url text, p_variaveis text[],
  p_nome text, p_produto text)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select
    case when p_imagem_url is null then '[]'::jsonb
    else jsonb_build_array(jsonb_build_object('type', 'header', 'parameters', jsonb_build_array(
      jsonb_build_object('type', 'image', 'image', jsonb_build_object('link',
        replace(p_imagem_url, '{nome}', public._url_codificar(nullif(p_nome, 'tudo bem')))))))) end
    || case when coalesce(cardinality(p_variaveis), 0) = 0 then '[]'::jsonb
    else jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', (
      select jsonb_agg(jsonb_build_object('type', 'text', 'text',
               case v when 'nome' then p_nome
                      when 'produto_ultimo_pedido' then coalesce(p_produto, '')
                      when 'loja' then (select e.nome from empresas e where e.id = p_empresa_id) end) order by i)
      from unnest(p_variaveis) with ordinality u(v, i)))) end
$function$;
revoke all on function public._campanha_componentes(uuid, text, text[], text, text) from public, anon, authenticated;

-- Fila: contatos liberados pelo Gestor + componentes configuráveis + texto configurável
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.campanhas_pendentes_envio_automatico(integer)'::regprocedure);
  if position('envio_liberado_em' in d) > 0 then
    return; -- já aplicado
  end if;
  n := d;

  n := replace(n, $a$ca.envio_atraso_minutos, ew.phone_number_id,$a$,
    $b$ca.envio_atraso_minutos, ew.phone_number_id, cc.envio_liberado_em, ca.modelo_imagem_url, ca.modelo_variaveis, ca.modelo_texto,$b$);

  n := replace(n, $a$    where ca.envio_automatico and ca.modelo_whatsapp is not null and ca.deleted_at is null
      and cc.enviado_em is null and not cc.grupo_controle and cc.recomprado_em is null
      and cc.envio_auto_tentativas < 3
      and (ca.origem_sistema = 'carrinho_abandonado' or cc.criado_em <= now() - make_interval(mins => ca.envio_atraso_minutos))
      and cc.criado_em > now() - interval '24 hours'
      and (ca.origem_sistema = 'carrinho_abandonado'
           or extract(hour from now() at time zone 'America/Sao_Paulo') between 8 and 19)$a$,
$b$    where ca.modelo_whatsapp is not null and ca.deleted_at is null
      and cc.enviado_em is null and not cc.grupo_controle and cc.recomprado_em is null
      and cc.envio_auto_tentativas < 3
      and ((ca.envio_automatico
            and (ca.origem_sistema = 'carrinho_abandonado' or cc.criado_em <= now() - make_interval(mins => ca.envio_atraso_minutos))
            and cc.criado_em > now() - interval '24 hours'
            and (ca.origem_sistema = 'carrinho_abandonado'
                 or extract(hour from now() at time zone 'America/Sao_Paulo') between 8 and 19))
        -- liberado pelo Gestor (botão "Enviar pelo WhatsApp oficial")
        or (cc.envio_liberado_em > now() - interval '24 hours'
            and extract(hour from now() at time zone 'America/Sao_Paulo') between 8 and 19))$b$);

  n := replace(n, $a$      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', primeiro_nome)))) as x_comp,
      case b.modelo_whatsapp$a$,
$b$      public._campanha_componentes(b.empresa_id, b.modelo_imagem_url, b.modelo_variaveis, primeiro_nome, pr.produto) as x_comp,
      case when b.modelo_texto is not null then
        replace(replace(replace(b.modelo_texto, '{nome}', primeiro_nome), '{produto}', coalesce(pr.produto, '')),
          '{loja}', coalesce((select e.nome from empresas e where e.id = b.empresa_id), ''))
      else case b.modelo_whatsapp$b$);

  n := replace(n, $a$        else '[modelo ' || b.modelo_whatsapp || ' enviado para ' || primeiro_nome || ']'
      end as x_txt,$a$,
$b$        else '[modelo ' || b.modelo_whatsapp || ' enviado para ' || primeiro_nome || ']'
      end end as x_txt,$b$);

  n := replace(n, $a$ as primeiro_nome) n
    where b.origem_sistema is distinct from 'carrinho_abandonado'
       or (exists$a$,
$b$ as primeiro_nome) n
    cross join lateral (select case when 'produto_ultimo_pedido' = any(b.modelo_variaveis)
                                    then public._campanha_produto_ultimo_pedido(b.cliente_id) end as produto) pr
    where (pr.produto is not null or not ('produto_ultimo_pedido' = any(b.modelo_variaveis)))
      and (b.origem_sistema is distinct from 'carrinho_abandonado'
       or (exists$b$);

  n := replace(n, $a$           and public._whatsapp_nao_atender(b.empresa_id, b.telefone) is null)
  ),
  aviso_petcash as ($a$,
$b$           and public._whatsapp_nao_atender(b.empresa_id, b.telefone) is null))
  ),
  aviso_petcash as ($b$);

  if (length(n) - length(d)) < 800 or position('envio_liberado_em > now()' in n) = 0
     or position('_campanha_componentes(' in n) = 0 or position('end end as x_txt' in n) = 0
     or position('as produto) pr' in n) = 0 or position('is null))' in n) = 0 then
    raise exception 'fila: algum ponto de troca não foi encontrado';
  end if;
  execute n;
end
$do$;

-- Botão do Gestor: libera os próximos N contatos (por prioridade) pro envio oficial
create or replace function public.campanha_liberar_envio_oficial(p_campanha_id uuid, p_qtd integer default 30,
  p_controle_pct integer default 0)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_camp campanhas_ativacao%rowtype;
  v_liberados integer := 0;
  v_controle integer := 0;
  v_sem_produto integer := 0;
  v_restantes integer := 0;
begin
  select * into v_camp from campanhas_ativacao where id = p_campanha_id;
  if v_camp.id is null or v_camp.empresa_id <> get_empresa_id() then
    raise exception 'Campanha não encontrada';
  end if;
  if v_camp.deleted_at is not null then
    raise exception 'Campanha arquivada';
  end if;
  if v_camp.modelo_whatsapp is null then
    raise exception 'Configure o modelo aprovado pela Meta antes de enviar';
  end if;
  if not exists (select 1 from empresa_whatsapp ew where ew.empresa_id = v_camp.empresa_id and ew.status = 'conectado') then
    raise exception 'O WhatsApp oficial da loja não está conectado';
  end if;
  p_qtd := least(greatest(coalesce(p_qtd, 0), 0), 500);
  p_controle_pct := least(greatest(coalesce(p_controle_pct, 0), 0), 50);

  create temporary table _lib on commit drop as
  with cand as (
    select cc.id, cc.prioridade_ordenacao, cc.criado_em,
      (select c.id from clientes c
        where c.empresa_id = cc.empresa_id and c.deleted_at is null
          and (c.id = cc.cliente_id
            or right(regexp_replace(c.telefone, '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11)
            or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11))
        order by (c.id = cc.cliente_id) desc, c.aceita_lembrete_whatsapp desc, c.created_at desc
        limit 1) as cliente_id
    from campanha_contatos cc
    where cc.campanha_id = p_campanha_id and cc.enviado_em is null and cc.envio_liberado_em is null
      and not cc.grupo_controle and cc.recomprado_em is null
      and length(regexp_replace(cc.telefone, '\D', '', 'g')) >= 12
      and public._whatsapp_nao_atender(cc.empresa_id, cc.telefone) is null
  )
  select cand.*,
    case when 'produto_ultimo_pedido' = any(v_camp.modelo_variaveis)
         then public._campanha_produto_ultimo_pedido(cand.cliente_id) end as produto
  from cand
  join clientes cl on cl.id = cand.cliente_id and cl.aceita_lembrete_whatsapp
  -- não manda 2 campanhas pro mesmo cliente em menos de 3 dias
  where not exists (select 1 from campanha_contatos o
                     where o.empresa_id = v_camp.empresa_id and o.cliente_id = cand.cliente_id
                       and o.campanha_id <> p_campanha_id and o.enviado_em > now() - interval '3 days');

  select count(*) into v_sem_produto from _lib
   where 'produto_ultimo_pedido' = any(v_camp.modelo_variaveis) and produto is null;

  with escolhidos as (
    select l.id, random() * 100 < p_controle_pct as controle
    from _lib l
    where l.produto is not null or not ('produto_ultimo_pedido' = any(v_camp.modelo_variaveis))
    order by l.prioridade_ordenacao nulls last, l.criado_em
    limit p_qtd
  ), upd as (
    update campanha_contatos cc
       set envio_liberado_em = now(),
           grupo_controle = e.controle,
           cliente_id = coalesce(cc.cliente_id, (select l.cliente_id from _lib l where l.id = cc.id))
      from escolhidos e
     where cc.id = e.id
    returning e.controle
  )
  select count(*) filter (where not controle), count(*) filter (where controle) into v_liberados, v_controle from upd;

  select count(*) into v_restantes from _lib l
   where (l.produto is not null or not ('produto_ultimo_pedido' = any(v_camp.modelo_variaveis)))
     and not exists (select 1 from campanha_contatos cc where cc.id = l.id and cc.envio_liberado_em is not null);

  insert into eventos_sistema (tipo_evento, tabela_origem, registro_id, dados)
  values ('campanha_envio_oficial_liberado', 'campanhas_ativacao', p_campanha_id,
          jsonb_build_object('empresa_id', v_camp.empresa_id, 'liberados', v_liberados, 'controle', v_controle,
                             'sem_produto', v_sem_produto, 'restantes', v_restantes, 'usuario', auth.uid()));

  return jsonb_build_object('liberados', v_liberados, 'controle', v_controle,
                            'sem_produto', v_sem_produto, 'restantes', v_restantes);
end;
$function$;
revoke all on function public.campanha_liberar_envio_oficial(uuid, integer, integer) from public, anon;
grant execute on function public.campanha_liberar_envio_oficial(uuid, integer, integer) to authenticated;

-- Prévia do botão (quantos podem receber agora), sem gravar nada
create or replace function public.campanha_previa_envio_oficial(p_campanha_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_camp campanhas_ativacao%rowtype;
  v_aptos integer;
  v_aguardando integer;
  v_enviados integer;
begin
  select * into v_camp from campanhas_ativacao where id = p_campanha_id;
  if v_camp.id is null or v_camp.empresa_id <> get_empresa_id() then
    raise exception 'Campanha não encontrada';
  end if;
  select count(*) into v_aptos
  from campanha_contatos cc
  where cc.campanha_id = p_campanha_id and cc.enviado_em is null and cc.envio_liberado_em is null
    and not cc.grupo_controle and cc.recomprado_em is null
    and length(regexp_replace(cc.telefone, '\D', '', 'g')) >= 12
    and exists (select 1 from clientes c
                 where c.empresa_id = cc.empresa_id and c.deleted_at is null and c.aceita_lembrete_whatsapp
                   and (c.id = cc.cliente_id
                     or right(regexp_replace(c.telefone, '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11)
                     or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11)));
  select count(*) filter (where cc.envio_liberado_em > now() - interval '24 hours' and cc.enviado_em is null and not cc.grupo_controle),
         count(*) filter (where cc.enviado_em is not null and cc.enviado_automatico)
    into v_aguardando, v_enviados
  from campanha_contatos cc where cc.campanha_id = p_campanha_id;
  return jsonb_build_object('aptos', v_aptos, 'aguardando', v_aguardando, 'enviados_oficial', v_enviados);
end;
$function$;
revoke all on function public.campanha_previa_envio_oficial(uuid) from public, anon;
grant execute on function public.campanha_previa_envio_oficial(uuid) to authenticated;
