-- 03/12 — ajustes da auditoria da atendente (já aplicados em produção via SQL; este arquivo é o registro).
-- n8n wf jJ1pRnb7TQDgIajk também mudou: "Resumo do pedido" (turno_msg/turno_ate no cliente_mandou_mais),
-- "Montar instruções" (localização pedida pelo aviso do iFood/99 -> só agradecer; animal achado/perdido -> não vender,
-- chamar a loja) e "Limpar texto" (sem oferta depois do comprovante ou do resumo do pedido).
-- Backups: _backup_funcoes '*_03_12_antes' / 'whatsapp_atendente_fechar_pendente_03_12_v1'.

-- (1) Karolzinha: foto da receita + texto no mesmo segundo -> o texto espera a leitura e a mídia responde pelo turno.
do $$
declare d text := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  a text := $q$  if v_ultima <> p_mensagem_id then
    return jsonb_build_object('seguir', false, 'motivo', 'tem_mensagem_mais_nova');
  end if;$q$;
  b text := $q$  -- 03/12 (Karolzinha): foto da receita + "pode me informar o valor" no mesmo segundo. A execução do texto
  -- respondeu antes da foto ser lida (IA só viu "o valor" e ofereceu Pedigree) e a da foto foi descartada
  -- por não ser a última. Agora: foto/áudio ainda sendo lido -> o texto espera (marca aguardando_midia) e
  -- quem responde é a execução da mídia, quando não sobrar nenhuma pendente (2 receitas = espera as 2).
  declare v_pend boolean; v_e_midia boolean;
  begin
    select exists (select 1 from mensagens pm
                   where pm.conversa_id = v_cv.id and pm.direcao = 'incoming' and pm.id <> p_mensagem_id
                     and pm.tipo in ('image', 'audio', 'voice') and pm.transcricao is null
                     and pm.created_at > now() - interval '2 minutes'
                     and (select (x->>'ler')::boolean or (x->>'transcrever')::boolean from whatsapp_atendente_midia(pm.id) x))
      into v_pend;
    v_e_midia := v_msg.tipo in ('image', 'audio', 'voice');
    if v_ultima <> p_mensagem_id then
      if not (v_e_midia and not v_pend
              and coalesce((v_cv.contexto->>'aguardando_midia')::timestamptz, '-infinity') > now() - interval '3 minutes') then
        return jsonb_build_object('seguir', false, 'motivo', 'tem_mensagem_mais_nova');
      end if;
      -- a mídia responde pelo turno inteiro; o "Resumo do pedido" não conta como "cliente mandou mais" o que já tinha chegado
      update conversas set contexto = (contexto - 'aguardando_midia')
             || jsonb_build_object('turno_msg', p_mensagem_id, 'turno_ate', (select max(created_at) from mensagens where conversa_id = v_cv.id and direcao = 'incoming'))
      where id = v_cv.id;
    elsif v_pend then
      update conversas set contexto = coalesce(contexto, '{}'::jsonb) || jsonb_build_object('aguardando_midia', now()) where id = v_cv.id;
      return jsonb_build_object('seguir', false, 'motivo', 'esperando_midia');
    end if;
  end;$q$;
begin
  if position('aguardando_midia' in d) > 0 then return; end if;
  execute replace(d, a, b);
end $$;

-- (2) Patricia M.: "FoliB" colado não achava "Foli B".
do $$
declare d text := pg_get_functiondef('public.whatsapp_atendente_buscar_produto'::regproc);
  a text := $q$  v_consulta_cliente := p_consulta;
$q$;
  b text := $q$  -- 03/12 (Patricia M.): "FoliB" colado não achava "Foli B". Palavra que não existe no catálogo, mas existe
  -- com espaço no meio, vira a forma do catálogo (antes da cópia do texto do cliente, que mede a relevância).
  declare v_pw text; v_achado text; v_pat text;
  begin
    for v_pw in select distinct w from regexp_split_to_table(lower(unaccent(p_consulta)), '[^a-z0-9]+') w where length(w) between 4 and 20 loop
      if not exists (select 1 from produtos where empresa_id = p_empresa_id and ativo and lower(unaccent(nome)) ~ ('\m' || v_pw || '\M')) then
        v_pat := '\m(' || regexp_replace(v_pw, '(.)(?!$)', '\1 ?', 'g') || ')\M';
        select substring(lower(unaccent(nome)) from v_pat) into v_achado
        from produtos where empresa_id = p_empresa_id and ativo
          and replace(lower(unaccent(nome)), ' ', '') like '%' || v_pw || '%' and lower(unaccent(nome)) ~ v_pat
        limit 1;
        if v_achado like '% %' then p_consulta := regexp_replace(p_consulta, '\m' || v_pw || '\M', v_achado, 'gi'); end if;
      end if;
    end loop;
  end;
  v_consulta_cliente := p_consulta;
$q$;
begin
  if position('Patricia M.' in d) > 0 then return; end if;
  execute replace(d, a, b);
end $$;

-- (5) Patricia P.: "Hj só a ração" + pergunta de prazo também fecha o pedido pendente do lembrete.
do $$
declare d text := pg_get_functiondef('public.whatsapp_atendente_fechar_pendente(uuid,text)'::regprocedure);
  a1 text := $q$|n[ãa]o preciso|n[ãa]o, obrigad|n[ãa]o quero)';$q$;
  b1 text := $q$|n[ãa]o preciso|n[ãa]o, obrigad|n[ãa]o quero|s[oó] (a|o|essa|esse) ra[cç][aã]o|\m(hj|hoje) s[oó]\M)';$q$;
  a2 text := $q$|\mtem\M|\mquanto\M|\mvalor\M|\mpre[cç]o\M|\?)'$q$;
  b2 text := $q$|\mtem\M|\mquanto\M|\mvalor\M|\mpre[cç]o\M)'$q$;
begin
  if position('(hj|hoje)' in d) > 0 then return; end if;
  execute replace(replace(d, a1, b1), a2, b2);
end $$;
