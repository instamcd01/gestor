-- Convite de indicação (Lucas 01/12, 2ª rodada): 1 h depois de cada entrega, qualquer
-- hora, sem limite de 90 dias, só mensagem grátis (sem o modelo pago); cliente do iFood
-- que deixou o WhatsApp recebe a frente do panfleto APP10 (chave convite_ifood).

create or replace function public.campanhas_pendentes_envio_automatico(p_limite integer default 20)
returns table(contato_id uuid, empresa_id uuid, phone_number_id text, telefone text, modelo text, componentes jsonb, texto_registro text)
language sql
volatile
security definer
set search_path to 'public'
as $function$
  with base as (
    select cc.id, cc.empresa_id, cc.telefone, cc.nome_whatsapp, ca.modelo_whatsapp, ca.origem_sistema, cc.criado_em,
      ca.envio_atraso_minutos, ew.phone_number_id,
      (select c.id from clientes c
        where c.empresa_id = cc.empresa_id and c.deleted_at is null
          and (c.id = cc.cliente_id
            or right(regexp_replace(c.telefone, '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11)
            or right(regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g'), 11) = right(regexp_replace(cc.telefone, '\D', '', 'g'), 11))
        order by (c.id = cc.cliente_id) desc, c.aceita_lembrete_whatsapp desc, c.created_at desc
        limit 1) as cliente_id
    from campanha_contatos cc
    join campanhas_ativacao ca on ca.id = cc.campanha_id
    join empresa_whatsapp ew on ew.empresa_id = cc.empresa_id and ew.status = 'conectado'
    where ca.envio_automatico and ca.modelo_whatsapp is not null and ca.deleted_at is null
      and cc.enviado_em is null and not cc.grupo_controle and cc.recomprado_em is null
      and cc.envio_auto_tentativas < 3
      and (ca.origem_sistema = 'carrinho_abandonado' or cc.criado_em <= now() - make_interval(mins => ca.envio_atraso_minutos))
      and cc.criado_em > now() - interval '24 hours'
      and (ca.origem_sistema = 'carrinho_abandonado'
           or extract(hour from now() at time zone 'America/Sao_Paulo') between 8 and 19)
  ), campanhas as (
    select b.id as x_id, b.empresa_id as x_emp, b.phone_number_id as x_pn, regexp_replace(b.telefone, '\D', '', 'g') as x_tel,
      b.modelo_whatsapp as x_mod,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', primeiro_nome)))) as x_comp,
      case b.modelo_whatsapp
        when 'carrinho_lembrete_v1' then 'Oi, ' || primeiro_nome || '! Vi que você separou alguns itens no nosso site e não chegou a finalizar o pedido. Ficou alguma dúvida ou deu algum problema na hora de fechar? Se quiser, é só responder aqui que eu te ajudo 😊'
        else '[modelo ' || b.modelo_whatsapp || ' enviado para ' || primeiro_nome || ']'
      end as x_txt,
      b.criado_em as x_ordem
    from base b
    join clientes cl on cl.id = b.cliente_id and cl.aceita_lembrete_whatsapp
    cross join lateral (select coalesce(nullif(initcap(split_part(trim(coalesce(cl.nome, b.nome_whatsapp, '')), ' ', 1)), ''), 'tudo bem') as primeiro_nome) n
    where b.origem_sistema is distinct from 'carrinho_abandonado'
       or (exists (select 1 from carrinho ca
                   where ca.cliente_id = b.cliente_id and ca.status = 'ativo'
                     and ca.updated_at <= now() - make_interval(mins => b.envio_atraso_minutos)
                     and exists (select 1 from carrinho_itens ci where ci.carrinho_id = ca.id))
           and not exists (select 1 from pedidos p where p.cliente_id = b.cliente_id and p.created_at >= b.criado_em)
           -- 01/12 (auditoria): não lembrar carrinho de quem está conversando com a loja agora (Rayssa 26/11) nem de fornecedor.
           and not exists (select 1 from conversas cv join mensagens m on m.conversa_id = cv.id
                            where cv.empresa_id = b.empresa_id and m.created_at > now() - interval '3 hours'
                              and right(regexp_replace(cv.telefone, '\D', '', 'g'), 10) = right(regexp_replace(b.telefone, '\D', '', 'g'), 10))
           and public._whatsapp_nao_atender(b.empresa_id, b.telefone) is null)
  ),
  aviso_petcash as (
    select i.id, i.empresa_id, ew.phone_number_id, _telefone_whatsapp(ind.telefone), 'indicacao_petcash_v1'::text,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', n.n_ind),
        jsonb_build_object('type', 'text', 'text', n.n_am),
        jsonb_build_object('type', 'text', 'text', n.v_val),
        jsonb_build_object('type', 'text', 'text', n.v_ate)))),
      'Oi, ' || n.n_ind || '! 🎉 ' || n.n_am || ' fez o primeiro pedido com o seu código de indicação e caiu R$ ' || n.v_val
        || ' de PetCash pra você 🐾 Ele vale até ' || n.v_ate || ' e já desconta sozinho no seu próximo pedido pelo site.',
      i.created_at
    from indicacoes i
    join empresas e on e.id = i.empresa_id and 'indicacao_petcash_v1' = any(e.whatsapp_modelos_ativos)
    join empresa_whatsapp ew on ew.empresa_id = i.empresa_id and ew.status = 'conectado'
    join clientes ind on ind.id = i.indicador_cliente_id and ind.deleted_at is null
    left join clientes am on am.id = i.indicado_cliente_id
    left join petcash_creditos pc on pc.id = i.petcash_credito_id
    cross join lateral (select
        coalesce(nullif(initcap(split_part(trim(coalesce(ind.nome, '')), ' ', 1)), ''), 'tudo bem') as n_ind,
        coalesce(nullif(initcap(split_part(trim(coalesce(am.nome, '')), ' ', 1)), ''), 'Seu amigo') as n_am,
        _valor_curto(i.valor) as v_val,
        to_char(coalesce(pc.expira_em, i.created_at + interval '60 days') at time zone 'America/Sao_Paulo', 'DD/MM') as v_ate) n
    where i.status = 'creditado' and i.aviso_enviado_em is null and i.aviso_tentativas < 3
      and i.created_at > now() - interval '48 hours'
      and length(_telefone_whatsapp(ind.telefone)) >= 12
      and extract(hour from now() at time zone 'America/Sao_Paulo') between 8 and 20
  ),
  convite_base as (
    -- 01/12 (Lucas, 2ª rodada): 1 h depois de CADA entrega, a qualquer hora, sem limite
    -- de 90 dias ("é legal estar sempre lembrando"), só mensagem grátis (janela de 24 h
    -- aberta) — o modelo pago indicacao_convite_v1 não é mais usado.
    -- Site/WhatsApp (pedido que teve aviso de status): imagem /convite/<CODIGO> (Indique
    -- um amigo, até R$ 200/mês) + texto. iFood/99 (cliente deixou o WhatsApp): frente do
    -- panfleto APP10 (/convite/panfleto-app10.png, arquivo estático do site) + link ?cupom=APP10;
    -- chave 'convite_ifood' em whatsapp_modelos_ativos.
    -- Fora: "Tive um problema"; mesmo cliente com convite há menos de 12 h (2 pedidos no dia);
    -- conversa em andamento (mensagem há menos de 15 min) espera.
    select distinct on (c.cliente_id) c.*,
      e.nome as loja, _valor_curto(e.indicacao_valor_amigo) as v_amigo, _valor_curto(e.indicacao_valor_indicador) as v_ind,
      _valor_curto(e.indicacao_valor_indicador * coalesce(e.indicacao_limite_mes, 20)) as v_teto,
      (select d.dominio_customizado from catalogo_dominios_publico d
        where d.catalogo_slug = e.catalogo_slug order by d.principal desc limit 1) as dominio,
      n.n_cl
    from (
      select p.id, p.empresa_id, ew.phone_number_id, h.entregue_em, cl.id as cliente_id, cl.nome as nome_cliente,
        (p.marketplace_id is not null) as ifood,
        case when p.marketplace_id is null then _telefone_whatsapp(cl.telefone)
             else regexp_replace(coalesce(cl.whatsapp_informado, ''), '\D', '', 'g') end as tel
      from (select hs.pedido_id, max(hs.criado_em) as entregue_em
              from pedido_status_historico hs
             where hs.status = 'entregue' and hs.criado_em > now() - interval '23 hours'
             group by hs.pedido_id) h
      join pedidos p on p.id = h.pedido_id and p.status = 'entregue' and p.deleted_at is null
      join empresa_whatsapp ew on ew.empresa_id = p.empresa_id and ew.status = 'conectado'
      join clientes cl on cl.id = p.cliente_id and cl.deleted_at is null
      where h.entregue_em <= now() - interval '1 hour'
        and (p.marketplace_id is not null
             or exists (select 1 from eventos_sistema es
                         where es.tipo_evento = 'notificacao_status_pedido_enviada' and es.created_at > now() - interval '3 days'
                           and es.registro_id = p.id))
        and not exists (select 1 from eventos_sistema es
                         where es.tipo_evento = 'pedido_entregue_resposta' and es.created_at > now() - interval '2 days'
                           and es.registro_id = p.id and es.dados->>'acao' = 'problema')
        and not exists (select 1 from convites_indicacao_pedido ci
                         where ci.pedido_id = p.id and (ci.enviado_em is not null or ci.tentativas >= 3))
        and not exists (select 1 from convites_indicacao_pedido ci
                         where ci.cliente_id = cl.id and ci.enviado_em > now() - interval '12 hours')
    ) c
    join empresas e on e.id = c.empresa_id
    cross join lateral (select coalesce(nullif(initcap(split_part(trim(coalesce(c.nome_cliente, '')), ' ', 1)), ''), 'tudo bem') as n_cl) n
    where length(c.tel) >= 12
      and (case when c.ifood then 'convite_ifood' = any(e.whatsapp_modelos_ativos)
                else e.indicacao_ativo and 'convite_imagem' = any(e.whatsapp_modelos_ativos) end)
      -- APP10 é só pro 1º pedido pelo site: cliente do iFood que já comprou fora do app não recebe
      and (not c.ifood or not exists (
            select 1 from pedidos p2 join clientes c2 on c2.id = p2.cliente_id
             where p2.empresa_id = c.empresa_id and p2.marketplace_id is null and p2.deleted_at is null
               and p2.status not in ('cancelado', 'aguardando_pagamento')
               and right(regexp_replace(coalesce(c2.telefone, ''), '\D', '', 'g'), 9) = right(c.tel, 9)))
      -- janela de 24 h da Meta aberta (margem de 1 h): o cliente escreveu/tocou num botão há menos de 23 h
      and exists (select 1 from conversas cv join mensagens m on m.conversa_id = cv.id
                   where cv.empresa_id = c.empresa_id and m.direcao = 'incoming'
                     and m.created_at > now() - interval '23 hours'
                     and right(regexp_replace(cv.telefone, '\D', '', 'g'), 10) = right(c.tel, 10))
      and not exists (select 1 from conversas cv join mensagens m on m.conversa_id = cv.id
                       where cv.empresa_id = c.empresa_id and m.created_at > now() - interval '15 minutes'
                         and right(regexp_replace(cv.telefone, '\D', '', 'g'), 10) = right(c.tel, 10))
      and public._whatsapp_nao_atender(c.empresa_id, c.tel) is null
    order by c.cliente_id, c.entregue_em
  ),
  convite_livre_base as (
    select cb.*, case when cb.ifood then 'APP10' else _codigo_indicacao_cliente(cb.empresa_id, cb.cliente_id) end as codigo
    from convite_base cb
    where cb.dominio is not null
  ),
  convite_livre as (
    -- 1) imagem; a legenda vai junto quando encaminha/posta no status
    select l.id, l.empresa_id, l.phone_number_id, l.tel, '_livre'::text,
      jsonb_build_object('type', 'image', 'image', case when l.ifood then jsonb_build_object(
        'link', 'https://' || l.dominio || '/convite/app10?n=' || (select string_agg(case when t.ch ~ '^[A-Za-z0-9]$' then t.ch
        else regexp_replace(upper(encode(convert_to(t.ch, 'UTF8'), 'hex')), '(..)', '%', 'g') end, '' order by t.i)
        from regexp_split_to_table(l.n_cl, '') with ordinality t(ch, i)) || '&v=1',
        'caption', '🐾 R$ 10 de desconto no seu 1º pedido pelo site da ' || l.loja || ' com o código *APP10*. '
          || 'Pedindo por este link o desconto já entra sozinho: https://' || l.dominio || '/?cupom=APP10')
      else jsonb_build_object(
        -- a Meta guarda a mídia pelo endereço: mudou o desenho, muda o ?v= (senão vai a imagem antiga)
        'link', 'https://' || l.dominio || '/convite/' || l.codigo || '?v=2',
        'caption', '🐾 Ganhe R$ ' || l.v_amigo || ' no seu 1º pedido na ' || l.loja || ' com o código *' || l.codigo
          || '*. Pedindo por este link o desconto já entra sozinho: https://' || l.dominio || '/?cupom=' || l.codigo
          || E'\n\nDepois é a sua vez: indique os amigos e ganhe até R$ ' || l.v_teto || ' por mês de PetCash 💛') end),
      '[imagem do convite com o código ' || l.codigo || ']',
      l.entregue_em
    from convite_livre_base l where l.codigo is not null
    union all
    -- 2) texto pro cliente, logo depois da imagem
    select l.id, l.empresa_id, l.phone_number_id, l.tel, '_livre'::text,
      jsonb_build_object('type', 'text', 'text', jsonb_build_object('preview_url', false, 'body', t.txt)),
      t.txt,
      l.entregue_em + interval '1 millisecond'
    from convite_livre_base l
    cross join lateral (select case when l.ifood then
        'Oi, ' || l.n_cl || '! 🐾 Aqui é da ' || l.loja || '. '
        || 'Sabia que no nosso site o mesmo pedido sai mais barato que no app? E no 1º pedido por lá ainda tem R$ 10 de desconto com o código APP10 😉'
      else
        'Oi, ' || l.n_cl || E'! 🐾 Sabia que a ração do seu pet pode sair *de graça*? 🎁

'
        || 'É só compartilhar essa imagem com os amigos que têm pet (ou postar no seu status). '
        || 'Quem fizer o 1º pedido pelo site com o seu código ganha R$ ' || l.v_amigo || ' de desconto, e você ganha R$ '
        || l.v_ind || ' de PetCash por amigo, até *R$ ' || l.v_teto || ' por mês* pra gastar aqui 💛'
      end as txt) t
    where l.codigo is not null
  ),
  ifood_saiu as (
    select s.id, s.empresa_id, ew.phone_number_id, cl.whatsapp_informado, 'pedido_saiu_entrega_v2'::text,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', mp.numero_exibicao)))),
      'Seu pedido #' || mp.numero_exibicao || ' saiu para entrega 🛵',
      s.created_at
    from ifood_chat_envios s
    join marketplace_pedidos mp on mp.marketplace_order_id = s.order_id
    join pedidos p on p.id = mp.pedido_id and p.status <> 'cancelado'
    join clientes cl on cl.id = p.cliente_id and cl.deleted_at is null
    join empresa_whatsapp ew on ew.empresa_id = s.empresa_id and ew.status = 'conectado'
    where s.tipo = 'saiu' and s.whatsapp_enviado_em is null and s.whatsapp_tentativas < 3
      and s.created_at > now() - interval '90 minutes'
      and length(coalesce(cl.whatsapp_informado, '')) >= 12
      and coalesce(p.tipo_entrega_marketplace, 'DELIVERY') <> 'TAKEOUT'
  ),
  -- iFood: cliente deixou o WhatsApp no chat → loja chama pedindo a localização.
  -- Só até 60 min depois da resposta e antes de o pedido sair (depois disso o
  -- "saiu para entrega" já faz o contato).
  ifood_localizacao as (
    select r.id, r.empresa_id, ew.phone_number_id, r.telefone_resposta, 'ifood_localizacao_v1'::text,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', mp.numero_exibicao)))),
      'Oi! Aqui é da Delivery Pet 🐾 Recebemos o seu pedido #' || mp.numero_exibicao
        || ' do iFood e ele já está sendo separado. Pra agilizar a entrega, manda a sua localização aqui 📍 (clipe > Localização > Localização atual). Assim o entregador vai direto, sem precisar procurar.',
      r.resposta_em
    from ifood_chat_envios r
    join empresas e on e.id = r.empresa_id and 'ifood_localizacao_v1' = any(e.whatsapp_modelos_ativos)
    join marketplace_pedidos mp on mp.marketplace_order_id = r.order_id
    join pedidos p on p.id = mp.pedido_id and p.status <> 'cancelado'
    join empresa_whatsapp ew on ew.empresa_id = r.empresa_id and ew.status = 'conectado'
    where r.tipo = 'recebido' and r.telefone_resposta is not null
      and r.whatsapp_enviado_em is null and r.whatsapp_tentativas < 3
      and r.resposta_em > now() - interval '60 minutes'
      and coalesce(p.tipo_entrega_marketplace, 'DELIVERY') <> 'TAKEOUT'
      and not exists (select 1 from ifood_chat_envios s where s.order_id = r.order_id and s.tipo = 'saiu')
  )
  select x_id, x_emp, x_pn, x_tel, x_mod, x_comp, x_txt from (
    select * from campanhas
    union all select * from aviso_petcash
    union all select * from convite_livre
    union all select * from ifood_saiu
    union all select * from ifood_localizacao
  ) t
  order by x_ordem
  limit p_limite;
$function$;



-- Registro: no pedido do iFood a mensagem fica no WhatsApp que o cliente deixou (whatsapp_informado).
create or replace function public.campanha_registrar_envio_automatico(p_contato_id uuid, p_ok boolean, p_wamid text default null, p_erro text default null, p_texto text default null)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_empresa uuid;
  v_tel text;
  v_cliente uuid;
begin
  -- O mesmo robô (n8n 5KnFu697UuatkvmI) envia campanha, aviso de PetCash de
  -- indicação, convite pra indicar (id do PEDIDO desde 01/12; antes id da
  -- avaliacoes_google_pedidas) e o "saiu para entrega" do iFood: o id diz de qual tabela veio.
  select cc.empresa_id, regexp_replace(cc.telefone, '\D', '', 'g') into v_empresa, v_tel
    from campanha_contatos cc where cc.id = p_contato_id;
  if found then
    if p_ok then
      update campanha_contatos set enviado_em = now(), enviado_automatico = true, envio_auto_erro = null where id = p_contato_id;
    else
      update campanha_contatos set envio_auto_tentativas = envio_auto_tentativas + 1, envio_auto_erro = left(p_erro, 500) where id = p_contato_id;
    end if;
  else
    select i.empresa_id, _telefone_whatsapp(c.telefone) into v_empresa, v_tel
      from indicacoes i join clientes c on c.id = i.indicador_cliente_id where i.id = p_contato_id;
    if found then
      if p_ok then
        update indicacoes set aviso_enviado_em = now(), aviso_erro = null where id = p_contato_id;
      else
        update indicacoes set aviso_tentativas = aviso_tentativas + 1, aviso_erro = left(p_erro, 500) where id = p_contato_id;
      end if;
    else
      select p.empresa_id, case when p.marketplace_id is null then _telefone_whatsapp(c.telefone) else regexp_replace(coalesce(c.whatsapp_informado, ''), '\D', '', 'g') end, c.id into v_empresa, v_tel, v_cliente
        from pedidos p join clientes c on c.id = p.cliente_id where p.id = p_contato_id;
      if found then
        -- convite de indicação depois do Entregue (imagem + texto vêm com o mesmo id:
        -- enviado_em fica com o 1º sucesso)
        insert into convites_indicacao_pedido as ci (pedido_id, empresa_id, cliente_id, enviado_em, tentativas, erro)
        values (p_contato_id, v_empresa, v_cliente,
                case when p_ok then now() end, case when p_ok then 0 else 1 end, case when p_ok then null else left(p_erro, 500) end)
        on conflict (pedido_id) do update set
          enviado_em = coalesce(ci.enviado_em, excluded.enviado_em),
          tentativas = ci.tentativas + case when p_ok then 0 else 1 end,
          erro = case when p_ok then ci.erro else excluded.erro end;
      else
        select a.empresa_id, _telefone_whatsapp(c.telefone) into v_empresa, v_tel
          from avaliacoes_google_pedidas a join clientes c on c.id = a.cliente_id where a.id = p_contato_id;
        if found then
          if p_ok then
            update avaliacoes_google_pedidas set convite_indicacao_enviado_em = now(), convite_indicacao_erro = null where id = p_contato_id;
          else
            update avaliacoes_google_pedidas set convite_indicacao_tentativas = convite_indicacao_tentativas + 1,
                   convite_indicacao_erro = left(p_erro, 500) where id = p_contato_id;
          end if;
        else
          select s.empresa_id, cl.whatsapp_informado into v_empresa, v_tel
            from ifood_chat_envios s
            join marketplace_pedidos mp on mp.marketplace_order_id = s.order_id
            join pedidos p on p.id = mp.pedido_id
            join clientes cl on cl.id = p.cliente_id
           where s.id = p_contato_id;
          if not found then return; end if;
          if p_ok then
            update ifood_chat_envios set whatsapp_enviado_em = now(), whatsapp_erro = null where id = p_contato_id;
          else
            update ifood_chat_envios set whatsapp_tentativas = whatsapp_tentativas + 1, whatsapp_erro = left(p_erro, 500) where id = p_contato_id;
          end if;
        end if;
      end if;
    end if;
  end if;

  if p_ok and p_wamid is not null and p_texto is not null then
    perform whatsapp_gravar_mensagem(v_empresa, v_tel, null,
      jsonb_build_object('id', p_wamid, 'type', 'text', 'text', jsonb_build_object('body', p_texto),
                         'timestamp', extract(epoch from now())::bigint::text),
      'outgoing', 'robo');
  end if;
end;
$function$;
