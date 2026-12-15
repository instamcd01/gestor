-- 15/12 (Lucas): Ensaio de Natal com IA.
-- Grátis pra quem fez pedido (com moldura Delivery Pet + nome do pet), só se o cliente aceitar e mandar a foto.
-- A conversa do ensaio é tratada aqui no banco ANTES da atendente (guarda): convite → "Quero" → foto → nome → fila.
-- A geração da grátis é feita pelo robô do Flow no PC do Lucas (gestor-conteudo-social/ensaio-natal), que lê a fila
-- com a service_role, gera, aplica a moldura, sobe no Storage e manda pela fila whatsapp_envios_pendentes.

create table if not exists public.ensaio_natal (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.empresas(id),
  cliente_id uuid,
  conversa_id uuid,
  telefone text not null,
  pedido_id uuid,
  tipo text not null default 'gratis' check (tipo in ('gratis', 'avulsa', 'pacote')),
  status text not null default 'convidado' check (status in
    ('convidado', 'aguardando_foto', 'aguardando_nome', 'na_fila', 'gerando', 'enviado', 'erro', 'recusado')),
  pet_nome text,
  foto_media_id text,
  foto_mensagem_id uuid,
  resultado_path text,
  tentativas int not null default 0,
  erro text,
  convidado_em timestamptz not null default now(),
  foto_em timestamptz,
  gerado_em timestamptz,
  enviado_em timestamptz,
  updated_at timestamptz not null default now()
);
create unique index if not exists ensaio_natal_1_gratis_por_cliente
  on public.ensaio_natal (empresa_id, right(telefone, 9)) where tipo = 'gratis';
create index if not exists ensaio_natal_fila on public.ensaio_natal (status, updated_at);

alter table public.ensaio_natal enable row level security;
drop policy if exists ensaio_natal_ver on public.ensaio_natal;
create policy ensaio_natal_ver on public.ensaio_natal for select to authenticated
  using (empresa_id = public.get_empresa_id());

insert into storage.buckets (id, name, public) values ('ensaio-natal', 'ensaio-natal', false)
on conflict (id) do nothing;

-- Coloca uma mensagem na fila de saída do WhatsApp (o n8n envia em poucos segundos).
create or replace function public._ensaio_natal_enviar(p_empresa uuid, p_conversa uuid, p_tel text, p_msg jsonb)
returns void language sql security definer set search_path to 'public' as $$
  insert into whatsapp_envios_pendentes (empresa_id, conversa_id, payload)
  values (p_empresa, p_conversa, jsonb_build_object('messaging_product', 'whatsapp', 'to', p_tel) || p_msg);
$$;

create or replace function public._ensaio_natal_texto(p_texto text)
returns jsonb language sql immutable as $$
  select jsonb_build_object('type', 'text', 'text', jsonb_build_object('body', p_texto));
$$;

-- Convite com 2 botões (só dentro da janela de 24 h do WhatsApp; fora dela precisa de modelo aprovado).
create or replace function public._ensaio_natal_convite()
returns jsonb language sql immutable as $$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object(
    'type', 'button',
    'body', jsonb_build_object('text',
      E'🎄 Presente de Natal da Delivery Pet pro seu pet!\n\nA gente transforma uma foto dele num *retrato de Natal* feito com inteligência artificial, com o nome dele na foto. É grátis pra quem pediu com a gente.\n\nQuer?'),
    'action', jsonb_build_object('buttons', jsonb_build_array(
      jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_quero', 'title', 'Quero! 📸')),
      jsonb_build_object('type', 'reply', 'reply', jsonb_build_object('id', 'ensaio_nao', 'title', 'Agora não'))))));
$$;

-- Teve pedido (fora de iFood/99, não cancelado) nos últimos 30 dias?
create or replace function public._ensaio_natal_tem_pedido(p_empresa uuid, p_tel text)
returns uuid language sql stable security definer set search_path to 'public' as $$
  select p.id from pedidos p
  left join clientes c on c.id = p.cliente_id
  where p.empresa_id = p_empresa and p.deleted_at is null
    and coalesce(p.status, '') not in ('cancelado', 'aguardando_pagamento')
    and p.created_at > now() - interval '30 days'
    and right(regexp_replace(coalesce(c.telefone, c.telefone_kyte, ''), '\D', '', 'g'), 9) = right(p_tel, 9)
  order by p.created_at desc limit 1;
$$;

-- Chamada pela guarda da atendente. Devolve 'ensaio_natal' quando a mensagem é do ensaio
-- (a atendente não responde) ou null (segue normal).
create or replace function public._ensaio_natal_interceptar(p_conversa uuid)
returns text language plpgsql security definer set search_path to 'public' as $$
declare
  v_cv conversas%rowtype;
  v_m mensagens%rowtype;
  v_e ensaio_natal%rowtype;
  v_tel text;
  v_txt text;
  v_botao text;
  v_nome text;
  v_pedido uuid;
begin
  select * into v_cv from conversas where id = p_conversa;
  if not found then return null; end if;
  select * into v_m from mensagens where conversa_id = p_conversa and direcao = 'incoming'
   order by created_at desc limit 1;
  if not found then return null; end if;
  v_tel := regexp_replace(coalesce(v_cv.telefone, ''), '\D', '', 'g');
  v_txt := lower(trim(coalesce(nullif(v_m.metadata->'whatsapp'->'text'->>'body', ''), v_m.conteudo, '')));
  v_botao := coalesce(v_m.metadata->'whatsapp'->'interactive'->'button_reply'->>'id',
                      v_m.metadata->'whatsapp'->'button'->>'payload');

  select * into v_e from ensaio_natal
   where empresa_id = v_cv.empresa_id and tipo = 'gratis' and right(telefone, 9) = right(v_tel, 9)
   limit 1;

  -- Entrada pelo link (site/iFood) ou pedido espontâneo: "quero a foto de natal do meu pet"
  if v_e.id is null then
    if v_txt !~ 'foto de natal|ensaio de natal|retrato de natal' then return null; end if;
    v_pedido := _ensaio_natal_tem_pedido(v_cv.empresa_id, v_tel);
    if v_pedido is null then
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        E'🎄 O retrato de Natal do seu pet é *presente* pra quem faz um pedido com a gente (de qualquer valor)!\n\nFaz seu pedido pelo site ou por aqui mesmo, e depois é só me mandar a foto do seu pet 📸\n👉 deliverypetexpress.com.br/loja/delivery-pet'));
      return 'ensaio_natal';
    end if;
    insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, pedido_id, status)
    values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, v_pedido, 'aguardando_foto')
    on conflict do nothing;
    perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
      E'Oba! 🎄 Me manda *1 foto do seu pet*, de frente e bem iluminada (dá pra ver bem o rostinho), e me diz o *nome* dele 🐾'));
    return 'ensaio_natal';
  end if;

  if v_e.status = 'convidado' then
    if v_botao = 'ensaio_quero' or v_txt ~ '^(quero|sim|quero!|bora|pode|claro|opa|aceito)' then
      update ensaio_natal set status = 'aguardando_foto', conversa_id = p_conversa, updated_at = now() where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        E'Oba! 🎄 Me manda *1 foto do seu pet*, de frente e bem iluminada (dá pra ver bem o rostinho), e me diz o *nome* dele 🐾'));
      return 'ensaio_natal';
    elsif v_botao = 'ensaio_nao' then
      update ensaio_natal set status = 'recusado', updated_at = now() where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        'Tudo bem! Se mudar de ideia até 23/12, é só mandar "foto de Natal" aqui 😊'));
      return 'ensaio_natal';
    end if;
    return null;
  end if;

  if v_e.status in ('aguardando_foto', 'aguardando_nome') then
    if v_m.tipo = 'image' and v_e.status = 'aguardando_foto' then
      v_nome := nullif(trim(v_m.metadata->'whatsapp'->'image'->>'caption'), '');
      if v_nome is not null and (length(v_nome) > 25 or v_nome ~ '\s\S+\s') then v_nome := null; end if;
      v_nome := coalesce(v_e.pet_nome, v_nome);
      update ensaio_natal set foto_media_id = v_m.metadata->'whatsapp'->'image'->>'id', foto_mensagem_id = v_m.id,
        foto_em = now(), pet_nome = v_nome, conversa_id = p_conversa,
        status = case when v_nome is null then 'aguardando_nome' else 'na_fila' end, updated_at = now()
       where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        case when v_nome is null then 'Que foto linda! 😍 Qual é o *nome* dele(a)? (vai escrito na foto)'
             else 'Recebi! 🎄 Em alguns minutos te mando o retrato de Natal do(a) *' || initcap(v_nome) || '*' end));
      return 'ensaio_natal';
    end if;
    -- Nome: resposta curta de texto (até 3 palavras), sem ser pergunta.
    if v_m.tipo = 'text' and v_e.pet_nome is null and length(v_txt) between 2 and 25
       and v_txt !~ '\?' and array_length(regexp_split_to_array(trim(v_txt), '\s+'), 1) <= 3 then
      v_nome := initcap(regexp_replace(trim(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo)),
                        '^(o nome (dele|dela) é|nome:?|é|ele se chama|ela se chama)\s+', '', 'i'));
      update ensaio_natal set pet_nome = v_nome, updated_at = now(),
        status = case when foto_media_id is null then 'aguardando_foto' else 'na_fila' end
       where id = v_e.id;
      perform _ensaio_natal_enviar(v_cv.empresa_id, p_conversa, v_tel, _ensaio_natal_texto(
        case when v_e.foto_media_id is null then 'Que nome lindo! Agora me manda a *foto* do(a) ' || v_nome || ' 📸'
             else 'Perfeito! 🎄 Em alguns minutos te mando o retrato de Natal do(a) *' || v_nome || '*' end));
      return 'ensaio_natal';
    end if;
  end if;
  return null;
exception when others then
  -- erro no ensaio nunca pode travar a atendente
  raise warning 'ensaio_natal interceptar: %', sqlerrm;
  return null;
end $$;

-- Liga o ensaio na guarda da atendente (roda antes de reação/mídia repetida/robô).
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  if position('_ensaio_natal_interceptar' in d) > 0 then return; end if;
  n := replace(d, 'public._whatsapp_atendente_guarda(v_cv.id, v_ultima_saida)',
    'coalesce(public._ensaio_natal_interceptar(v_cv.id), public._whatsapp_atendente_guarda(v_cv.id, v_ultima_saida))');
  if n = d then raise exception 'guarda da atendente não encontrada'; end if;
  execute n;
end $mig$;

-- Convite quando o pedido é ENTREGUE (fora iFood/99), se o cliente aceita WhatsApp e a janela de 24 h está aberta.
create or replace function public._ensaio_natal_convidar_pedido()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare v_tel text; v_cv conversas%rowtype; v_aceita boolean;
begin
  if new.status <> 'entregue' or old.status = 'entregue' or coalesce(new.origem_tipo, '') = 'marketplace'
     or new.cliente_id is null or now() > '2026-12-23 23:59:59-03' then return new; end if;
  select regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), coalesce(aceita_lembrete_whatsapp, false)
    into v_tel, v_aceita from clientes where id = new.cliente_id;
  if not v_aceita or length(v_tel) < 10 then return new; end if;
  if length(v_tel) = 11 then v_tel := '55' || v_tel; end if;
  if exists (select 1 from ensaio_natal where empresa_id = new.empresa_id and tipo = 'gratis' and right(telefone, 9) = right(v_tel, 9)) then
    return new;
  end if;
  select * into v_cv from conversas where empresa_id = new.empresa_id and right(regexp_replace(telefone, '\D', '', 'g'), 9) = right(v_tel, 9)
   order by updated_at desc limit 1;
  -- Sem janela aberta não dá pra mandar mensagem livre (o convite fica pro link do site/modelo).
  if v_cv.id is null or not exists (select 1 from mensagens where conversa_id = v_cv.id and direcao = 'incoming'
                                     and created_at > now() - interval '23 hours') then
    return new;
  end if;
  insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, pedido_id, status)
  values (new.empresa_id, new.cliente_id, v_cv.id, v_tel, new.id, 'convidado') on conflict do nothing;
  perform _ensaio_natal_enviar(new.empresa_id, v_cv.id, v_tel, _ensaio_natal_convite());
  return new;
exception when others then
  raise warning 'ensaio_natal convite: %', sqlerrm;
  return new;
end $$;

drop trigger if exists trg_ensaio_natal_convite on public.pedidos;
create trigger trg_ensaio_natal_convite after update of status on public.pedidos
  for each row execute function public._ensaio_natal_convidar_pedido();

-- Robô do PC: pega o próximo da fila (trava a linha) e devolve o que precisa pra baixar a foto na Meta.
create or replace function public.ensaio_natal_proximo()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype; v_token text;
begin
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and updated_at < now() - interval '15 minutes' and tentativas < 3;
  select * into v from ensaio_natal where status = 'na_fila' and tipo = 'gratis'
   order by updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  select access_token into v_token from empresa_whatsapp where empresa_id = v.empresa_id and status <> 'desconectado';
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'pet_nome', v.pet_nome, 'foto_media_id', v.foto_media_id, 'access_token', v_token);
end $$;

-- Robô do PC: terminou. Manda a foto (link assinado) + agradecimento e marca enviado; ou registra o erro.
create or replace function public.ensaio_natal_concluir(p_id uuid, p_path text, p_link text, p_erro text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('Ensaio de Natal falhou',
        'Não consegui gerar a foto de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || '): ' || left(p_erro, 200));
    end if;
    return jsonb_build_object('ok', true, 'status', 'erro');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_path, gerado_em = now(), enviado_em = now(), erro = null, updated_at = now()
   where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
    'image', jsonb_build_object('link', p_link, 'caption',
      '🎄 Feliz Natal, ' || coalesce(v.pet_nome, '') || E'! Presente da Delivery Pet 🦊🧡\n\nSe postar, marca a gente: *@deliverypetrj* 📸')));
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $$;

revoke all on function public.ensaio_natal_proximo() from public, anon, authenticated;
revoke all on function public.ensaio_natal_concluir(uuid, text, text, text) from public, anon, authenticated;
revoke all on function public._ensaio_natal_interceptar(uuid) from public, anon, authenticated;
grant execute on function public.ensaio_natal_proximo() to service_role;
grant execute on function public.ensaio_natal_concluir(uuid, text, text, text) to service_role;
