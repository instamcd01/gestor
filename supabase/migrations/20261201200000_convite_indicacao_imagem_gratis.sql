-- Convite de indicação (depois que o cliente abre o link de avaliação do Google)
-- vira IMAGEM + TEXTO grátis quando a janela de 24 h do WhatsApp está aberta.
--
-- Antes (19/11): sempre o modelo indicacao_convite_v1 (MARKETING, ~R$ 0,34 cada).
-- Agora (Lucas 01/12): se o cliente mandou mensagem nas últimas 23 h (quase
-- sempre: ele acabou de tocar em "Chegou certinho"), vão 2 mensagens livres
-- (categoria "service", grátis até 1.000/mês por número):
--   1) imagem no estilo do panfleto com o código DELE (site gestor-loja,
--      rota /convite/<CODIGO>) + legenda escrita PRO AMIGO (a legenda vai junto
--      quando ele encaminha a imagem ou posta no status) com o link ?cupom=;
--   2) texto pra ele: agradece e pede pra encaminhar/postar.
-- Janela fechada → continua o modelo pago, como antes.
--
-- O código é criado na hora se o cliente ainda não tem (origem 'whatsapp');
-- por isso a função passou de STABLE pra VOLATILE.
-- O n8n (5KnFu697UuatkvmI, nó "Enviar modelo") manda `componentes` como a
-- mensagem inteira quando modelo = '_livre'.
-- Liga/desliga: 'convite_imagem' em empresas.whatsapp_modelos_ativos.

create or replace function public._codigo_indicacao_cliente(p_empresa_id uuid, p_cliente_id uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  e record;
  v_cod text;
  v_nome text;
begin
  select codigo into v_cod from cupons
   where empresa_id = p_empresa_id and indicador_cliente_id = p_cliente_id and origem = 'indicacao' and ativo
   limit 1;
  if v_cod is not null then return v_cod; end if;
  -- código desativado pela loja (bloqueio de fraude) = não cria outro
  if exists (select 1 from cupons where empresa_id = p_empresa_id and indicador_cliente_id = p_cliente_id) then
    return null;
  end if;

  select indicacao_ativo, indicacao_valor_amigo, indicacao_pedido_minimo into e from empresas where id = p_empresa_id;
  if not coalesce(e.indicacao_ativo, false) then return null; end if;
  select nome into v_nome from clientes where id = p_cliente_id;

  begin
    insert into cupons (empresa_id, codigo, tipo_desconto, valor, ativo, escopo_tipo, origem, valor_minimo_pedido,
                        uso_maximo_por_cliente, apenas_primeiro_pedido, indicador_cliente_id, descricao, indicacao_origem)
    values (p_empresa_id, _gerar_codigo_indicacao(p_empresa_id, v_nome), 'fixo', e.indicacao_valor_amigo, true, 'pedido',
            'indicacao', e.indicacao_pedido_minimo, 1, true, p_cliente_id, 'Indicação de ' || coalesce(v_nome, 'cliente'), 'whatsapp')
    returning codigo into v_cod;
  exception when unique_violation then
    select codigo into v_cod from cupons
     where empresa_id = p_empresa_id and indicador_cliente_id = p_cliente_id and ativo limit 1;
  end;
  return v_cod;
end;
$function$;
revoke all on function public._codigo_indicacao_cliente(uuid, uuid) from public, anon, authenticated;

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
    select a.id, a.empresa_id, ew.phone_number_id, _telefone_whatsapp(cl.telefone) as tel, a.clicado_em, cl.id as cliente_id,
      n.n_cl, e.nome as loja, _valor_curto(e.indicacao_valor_amigo) as v_amigo, _valor_curto(e.indicacao_valor_indicador) as v_ind,
      _valor_curto(e.indicacao_valor_indicador * coalesce(e.indicacao_limite_mes, 20)) as v_teto,
      'indicacao_convite_v1' = any(e.whatsapp_modelos_ativos) as modelo_ativo,
      -- chave liga/desliga do envio em imagem (só ligar com a rota /convite/<CODIGO> do site no ar)
      'convite_imagem' = any(e.whatsapp_modelos_ativos) as livre_ligado,
      (select d.dominio_customizado from catalogo_dominios_publico d
        where d.catalogo_slug = e.catalogo_slug order by d.principal desc limit 1) as dominio,
      -- janela de 24 h da Meta aberta (margem de 1 h): o cliente escreveu/tocou num botão há menos de 23 h
      exists (select 1 from conversas cv join mensagens m on m.conversa_id = cv.id
               where cv.empresa_id = a.empresa_id and m.direcao = 'incoming'
                 and m.created_at > now() - interval '23 hours'
                 and right(regexp_replace(cv.telefone, '\D', '', 'g'), 10) = right(_telefone_whatsapp(cl.telefone), 10)) as janela
    from avaliacoes_google_pedidas a
    join empresas e on e.id = a.empresa_id and e.indicacao_ativo
    join empresa_whatsapp ew on ew.empresa_id = a.empresa_id and ew.status = 'conectado'
    join clientes cl on cl.id = a.cliente_id and cl.deleted_at is null
    cross join lateral (select coalesce(nullif(initcap(split_part(trim(coalesce(cl.nome, '')), ' ', 1)), ''), 'tudo bem') as n_cl) n
    where a.clicado_em is not null and a.convite_indicacao_enviado_em is null and a.convite_indicacao_tentativas < 3
      and a.clicado_em <= now() - interval '2 minutes'
      and a.clicado_em > now() - interval '23 hours'
      and length(_telefone_whatsapp(cl.telefone)) >= 12
      and extract(hour from now() at time zone 'America/Sao_Paulo') between 8 and 20
      and not exists (select 1 from avaliacoes_google_pedidas a2
                       where a2.cliente_id = a.cliente_id and a2.convite_indicacao_enviado_em > now() - interval '90 days')
  ),
  convite_livre_base as (
    select cb.*, _codigo_indicacao_cliente(cb.empresa_id, cb.cliente_id) as codigo
    from convite_base cb
    where cb.livre_ligado and cb.janela and cb.dominio is not null
  ),
  convite_livre as (
    -- 1) imagem; a legenda é PRO AMIGO (vai junto quando encaminha/posta no status)
    select l.id, l.empresa_id, l.phone_number_id, l.tel, '_livre'::text,
      jsonb_build_object('type', 'image', 'image', jsonb_build_object(
        -- a Meta guarda a mídia pelo endereço: mudou o desenho, muda o ?v= (senão vai a imagem antiga)
        'link', 'https://' || l.dominio || '/convite/' || l.codigo || '?v=2',
        'caption', '🐾 Ganhe R$ ' || l.v_amigo || ' no seu 1º pedido na ' || l.loja || ' com o código *' || l.codigo
          || '*. Pedindo por este link o desconto já entra sozinho: https://' || l.dominio || '/?cupom=' || l.codigo
          || E'\n\nDepois é a sua vez: indique os amigos e ganhe até R$ ' || l.v_teto || ' por mês de PetCash 💛')),
      '[imagem do convite com o código ' || l.codigo || ']',
      l.clicado_em
    from convite_livre_base l where l.codigo is not null
    union all
    -- 2) texto pro cliente, logo depois da imagem
    select l.id, l.empresa_id, l.phone_number_id, l.tel, '_livre'::text,
      jsonb_build_object('type', 'text', 'text', jsonb_build_object('preview_url', false, 'body',
        'Muito obrigada de verdade, ' || l.n_cl || '! ❤️ Essa imagem com o seu código é sua: encaminha pros amigos com pet ou posta no seu status 😉 '
        || 'Cada amigo ganha R$ ' || l.v_amigo || ' no 1º pedido pelo site e você ganha R$ ' || l.v_ind || ' de PetCash por amigo 🐾')),
      'Muito obrigada de verdade, ' || l.n_cl || '! ❤️ Essa imagem com o seu código é sua: encaminha pros amigos com pet ou posta no seu status 😉 '
        || 'Cada amigo ganha R$ ' || l.v_amigo || ' no 1º pedido pelo site e você ganha R$ ' || l.v_ind || ' de PetCash por amigo 🐾',
      l.clicado_em + interval '1 millisecond'
    from convite_livre_base l where l.codigo is not null
  ),
  convite as (
    -- janela fechada (ou sem domínio/código): modelo pago, como antes
    select cb.id, cb.empresa_id, cb.phone_number_id, cb.tel, 'indicacao_convite_v1'::text,
      jsonb_build_array(jsonb_build_object('type', 'body', 'parameters', jsonb_build_array(
        jsonb_build_object('type', 'text', 'text', cb.n_cl),
        jsonb_build_object('type', 'text', 'text', cb.v_amigo),
        jsonb_build_object('type', 'text', 'text', cb.v_ind)))),
      'Muito obrigada de verdade, ' || cb.n_cl || '! ❤️ Ah, se tiver algum amigo com pet, manda seu código pra ele: ele ganha R$ '
        || cb.v_amigo || ' no 1º pedido pelo site e você ganha R$ ' || cb.v_ind || ' de PetCash 🐾',
      cb.clicado_em
    from convite_base cb
    where cb.modelo_ativo
      and not exists (select 1 from convite_livre l where l.id = cb.id)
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
    union all select * from convite
    union all select * from ifood_saiu
    union all select * from ifood_localizacao
  ) t
  order by x_ordem
  limit p_limite;
$function$;

-- Dados públicos pra imagem do convite (rota do site usa a chave anon):
-- só código ATIVO de indicação, de loja com o programa ligado.
drop function if exists public.convite_indicacao_dados(text, text);
create function public.convite_indicacao_dados(p_slug text, p_codigo text)
returns table(codigo text, primeiro_nome text, valor_amigo numeric, pedido_minimo numeric, valor_indicador numeric, limite_mes integer)
language sql stable security definer set search_path to 'public' as $$
  select c.codigo, nullif(initcap(split_part(trim(coalesce(cl.nome, '')), ' ', 1)), ''),
         e.indicacao_valor_amigo, e.indicacao_pedido_minimo, e.indicacao_valor_indicador, e.indicacao_limite_mes
  from empresas e
  join cupons c on c.empresa_id = e.id and c.codigo = upper(trim(p_codigo))
                and c.origem = 'indicacao' and c.ativo and c.indicador_cliente_id is not null
  left join clientes cl on cl.id = c.indicador_cliente_id
  where e.catalogo_slug = p_slug and e.indicacao_ativo and e.deleted_at is null
  limit 1;
$$;
revoke all on function public.convite_indicacao_dados(text, text) from public;
grant execute on function public.convite_indicacao_dados(text, text) to anon, authenticated, service_role;
