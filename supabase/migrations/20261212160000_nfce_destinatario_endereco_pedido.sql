-- 12/12 (auditoria da atendente, pedido "Deus é Fiel." #11524): pedido criado pela atendente IA
-- tinha o endereço só no pedido (metadata.endereco_entrega), o cadastro do cliente ficava vazio e a
-- NFC-e de entrega saía sem endereço do destinatário -> Sefaz rejeitava (787). 3 notas rejeitadas.
-- (1) fiscal_nfce_payload: se o cadastro não tem rua, usa o endereço de entrega do pedido.
-- (2) whatsapp_atendente_gerar_pedido: preenche o endereço do cadastro do cliente quando está vazio.
-- Aplicado por replace() no texto da função (o resto fica igual); originais em _backup_funcoes (*_12_12_antes).
do $mig$
declare d text; n text;
begin
  -- (1) nota fiscal
  d := pg_get_functiondef('public.fiscal_nfce_payload(uuid)'::regprocedure);
  insert into _backup_funcoes (nome, def, em) values ('fiscal_nfce_payload_12_12_antes', d, now());
  n := replace(d,
    $o$'logradouro', nullif(trim(c.endereco),''), 'numero', coalesce(nullif(trim(c.numero),''),'S/N'), 'complemento', nullif(trim(c.complemento),''),
         'bairro', c.bairro,$o$,
    $n$'logradouro', coalesce(nullif(trim(c.endereco),''), nullif(trim(v_p.metadata->'endereco_entrega'->>'rua'),'')),
         'numero', coalesce(nullif(trim(c.numero),''),
                            case when nullif(trim(c.endereco),'') is null then nullif(trim(v_p.metadata->'endereco_entrega'->>'numero'),'') end, 'S/N'),
         'complemento', coalesce(nullif(trim(c.complemento),''),
                            case when nullif(trim(c.endereco),'') is null then nullif(trim(v_p.metadata->'endereco_entrega'->>'complemento'),'') end),
         'bairro', coalesce(nullif(trim(c.bairro),''), nullif(trim(v_p.metadata->'endereco_entrega'->>'bairro'),'')),$n$);
  if n = d then raise exception 'fiscal_nfce_payload: trecho do destinatário não encontrado'; end if;
  execute n;

  -- (2) pedido da atendente grava o endereço no cadastro vazio
  d := pg_get_functiondef('public.whatsapp_atendente_gerar_pedido(uuid,uuid,numeric,text,numeric,jsonb,jsonb,integer,integer)'::regprocedure);
  insert into _backup_funcoes (nome, def, em) values ('whatsapp_atendente_gerar_pedido_12_12_antes', d, now());
  n := replace(d,
    $o$  update conversas set contexto = coalesce(contexto, '{}'::jsonb)
         || jsonb_build_object('pedido_ia',$o$,
    $n$  -- 12/12: cadastro sem endereço -> grava o da entrega (nota fiscal e próximos pedidos usam)
  if nullif(trim(p_end->>'rua'), '') is not null then
    update clientes set
      endereco = trim(p_end->>'rua'),
      numero = nullif(trim(p_end->>'numero'), ''),
      complemento = nullif(trim(p_end->>'complemento'), ''),
      bairro = coalesce(nullif(trim(p_end->>'bairro'), ''), bairro),
      updated_at = now()
    where id = v_cv.cliente_id and coalesce(trim(endereco), '') = '';
  end if;

  update conversas set contexto = coalesce(contexto, '{}'::jsonb)
         || jsonb_build_object('pedido_ia',$n$);
  if n = d then raise exception 'gerar_pedido: trecho não encontrado'; end if;
  execute n;
end $mig$;

-- (3) nota: nome sem letras (ex.: "✨") vai como "Consumidor"
do $m$ declare d text; n text; begin
  d := pg_get_functiondef('public.fiscal_nfce_payload(uuid)'::regprocedure);
  n := replace(d, $o$(select jsonb_build_object('nome', c.nome,$o$,
                  $x$(select jsonb_build_object('nome', case when c.nome ~ '[A-Za-zÀ-ÿ]{2}' then c.nome else 'Consumidor' end,$x$);
  if n = d then raise exception 'nome não encontrado'; end if;
  execute n;
end $m$;

-- (4) gerar_pedido: cliente com apelido no lugar do nome ("Deus é Fiel.", "✨") -> grava a resposta ao
-- "Qual seu nome, pra eu colocar no pedido?" (a atendente pergunta perto de fechar; regra no n8n wf03 "Montar instruções").
do $m$ declare d text; n text; begin
  d := pg_get_functiondef('public.whatsapp_atendente_gerar_pedido(uuid,uuid,numeric,text,numeric,jsonb,jsonb,integer,integer)'::regprocedure);
  n := replace(d, $o$  -- 12/12: cadastro sem endereço -> grava o da entrega$o$,
$x$  -- 12/12 ("Deus é Fiel."): apelido do WhatsApp não é nome -> usa a resposta do cliente ao "qual seu nome"
  declare v_nome_cli text; v_resp text;
  begin
    select nome into v_nome_cli from clientes where id = v_cv.cliente_id;
    if v_nome_cli is null or v_nome_cli !~ '[A-Za-zÀ-ÿ]{2}'
       or v_nome_cli ~* '\m(deus|jesus|cristo|fiel|senhor|am[eé]m|gratid[aã]o|aben[cç]oad)' then
      select trim(regexp_replace(r.conteudo, '^(meu nome [eé]|me chamo|sou a?o?|[eé])\s+', '', 'i')) into v_resp
        from mensagens q
        join lateral (select conteudo from mensagens r where r.conversa_id = q.conversa_id and r.direcao = 'incoming'
                       and r.created_at > q.created_at order by r.created_at limit 1) r on true
       where q.conversa_id = v_cv.id and q.direcao = 'outgoing' and q.conteudo ~* 'qual (é )?(o )?seu nome'
       order by q.created_at desc limit 1;
      v_resp := regexp_replace(coalesce(v_resp, ''), '[[:space:][:punct:]]+$', '');
      if v_resp ~ '^[A-Za-zÀ-ÿ]{2,}( [A-Za-zÀ-ÿ]{1,}){0,4}$' and length(v_resp) <= 50
         and v_resp !~* '\m(pix|dinheiro|cart[aã]o|d[eé]bito|cr[eé]dito|maquininha|sim|n[aã]o|ok|obrigad[oa]|bom dia|boa tarde|boa noite|rua|estrada|avenida|deus|jesus|fiel|isso|pode|quero|tudo certo)\M' then
        update clientes set nome = initcap(v_resp), updated_at = now() where id = v_cv.cliente_id;
      end if;
    end if;
  end;

  -- 12/12: cadastro sem endereço -> grava o da entrega$x$);
  if n = d then raise exception 'anchor'; end if;
  execute n;
end $m$;
