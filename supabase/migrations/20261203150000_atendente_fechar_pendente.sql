-- 03/12 (Monica): atendente disse "Fechado! Vou separar" e o pedido não foi criado.
-- Causa: o lembrete de 02/12 ("precisa de mais alguma coisa?") faz o chamar_dono(fechar_pedido) devolver
-- ok:false e pede pra IA "chamar de novo" quando o cliente disser que não quer mais nada. Essa instrução só
-- existe no resultado da ferramenta da execução anterior; na execução seguinte a IA só vê as mensagens e
-- respondeu sem chamar a ferramenta.
-- Correção (já aplicada em produção via SQL; este arquivo é o registro):
--   1) chamar_dono guarda o pedido pronto em conversas.contexto.fechar_pendente quando o lembrete segura
--      (e apaga quando o resumo é gerado).
--   2) whatsapp_atendente_fechar_pendente roda no nó "Garantir aviso à loja" do n8n (wf jJ1pRnb7TQDgIajk,
--      coluna fechou_pendente): cliente respondeu que não quer mais nada -> fecha sozinho com o que guardou
--      (resumo/imagem e pedido na Fila saem pelo caminho normal). IA falou em "fechado/vou separar" mas o cliente
--      pediu algo a mais -> avisa a loja.
-- Backup da versão anterior: _backup_funcoes 'whatsapp_atendente_chamar_dono_03_12_antes'.

do $$
declare d text := pg_get_functiondef('public.whatsapp_atendente_chamar_dono'::regproc);
  a1 text := $q$jsonb_build_object('lembrete_em', now()) where id = v_cv.id;$q$;
  b1 text := $q$jsonb_build_object('lembrete_em', now())
                     -- 03/12 (Monica): guarda o pedido pronto; se o cliente disser que não quer mais nada e a IA não
                     -- chamar de novo, whatsapp_atendente_fechar_pendente fecha sozinho (a instrução de "chame de novo"
                     -- se perde na execução seguinte, que só vê as mensagens).
                     || case when array_length(v_falta, 1) is null then jsonb_build_object('fechar_pendente', jsonb_build_object(
                          'em', now(), 'resumo', p_resumo, 'itens', p_itens, 'rua', p_rua, 'numero', p_numero, 'complemento', p_complemento,
                          'bairro', p_bairro, 'referencia', p_referencia, 'pagamento', p_pagamento, 'distancia_km', p_distancia_km, 'horario', p_horario))
                        else '{}'::jsonb end
      where id = v_cv.id;$q$;
  a2 text := $q$set contexto = coalesce(contexto, '{}'::jsonb) || jsonb_build_object('chamou_dono_em', now(),$q$;
  b2 text := $q$set contexto = (coalesce(contexto, '{}'::jsonb) - case when v_cli is not null then 'fechar_pendente' else '' end) || jsonb_build_object('chamou_dono_em', now(),$q$;
begin
  if position('fechar_pendente' in d) > 0 then return; end if; -- já aplicado
  execute replace(replace(d, a1, b1), a2, b2);
end $$;

CREATE OR REPLACE FUNCTION public.whatsapp_atendente_fechar_pendente(p_mensagem_id uuid, p_saida text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
-- 03/12 (Monica): o lembrete ("precisa de mais alguma coisa?") segura o fechamento e pede pra IA chamar
-- chamar_dono de novo quando o cliente disser que não quer mais nada. Essa instrução só existe na execução
-- anterior; na seguinte a IA respondeu "Fechado! Vou separar" sem criar o pedido. Aqui o banco fecha sozinho.
-- Roda no nó "Garantir aviso à loja", depois da IA e antes do "Resumo do pedido" (que manda o resumo/imagem).
declare
  v_cv record; v_p jsonb; v_cli text; v_robo text; v_neg boolean; v_mais boolean; v_r jsonb;
begin
  select cv.id, cv.contexto into v_cv from mensagens m join conversas cv on cv.id = m.conversa_id where m.id = p_mensagem_id;
  if not found then return null; end if;
  v_p := v_cv.contexto->'fechar_pendente';
  if v_p is null then return null; end if;
  -- a IA já fechou nesta resposta, ou o pendente é velho
  if v_cv.contexto->'resumo_para_cliente'->>'mensagem_id' = p_mensagem_id::text
     or (v_p->>'em')::timestamptz < now() - interval '3 hours' then
    update conversas set contexto = contexto - 'fechar_pendente' where id = v_cv.id;
    return jsonb_build_object('acao', 'limpou');
  end if;

  -- o que o cliente disse desde o lembrete
  select string_agg(coalesce(nullif(m.transcricao, ''), m.conteudo, ''), ' \n ' order by m.created_at) into v_cli
  from mensagens m, mensagens mi
  where mi.id = p_mensagem_id and m.conversa_id = mi.conversa_id and m.direcao = 'incoming'
    and m.tipo not in ('revoke', 'reaction') and m.created_at > (v_p->>'em')::timestamptz and m.created_at <= mi.created_at;
  -- última fala do robô antes disso (tem que ser a pergunta do lembrete)
  select m.conteudo into v_robo from mensagens m, mensagens mi
  where mi.id = p_mensagem_id and m.conversa_id = mi.conversa_id and m.direcao = 'outgoing'
    and m.created_at > (v_p->>'em')::timestamptz and m.created_at < mi.created_at
  order by m.created_at desc limit 1;
  if v_cli is null or v_robo is null or v_robo !~ '\?' then return null; end if;

  v_neg := v_cli ~* '^\s*(n[ãa]o\M|nao\M|nada|s[oó] (isso|esse|essa|ele|ela|mesmo|a ra[cç][aã]o)|[eé] s[oó]\M|mais nada|apenas isso|obrigad|t[aá] bom|pode (fechar|mandar|ser)|ok\M|beleza|fechado|tudo certo|por enquanto|hoje n[ãa]o)'
           or v_cli ~* '(s[oó] isso|mais nada|nada mais|apenas isso|n[ãa]o preciso|n[ãa]o, obrigad|n[ãa]o quero)';
  v_mais := v_cli ~* '(quero|tamb[eé]m|coloca|bota|acrescenta|adiciona|inclui|manda (um|uma|mais)|mais (um|uma|\d)|\mtem\M|\mquanto\M|\mvalor\M|\mpre[cç]o\M|\?)'
            and v_cli !~* '(n[ãa]o quero|n[ãa]o preciso)';

  if v_neg and not v_mais then
    v_r := whatsapp_atendente_chamar_dono(p_mensagem_id, 'fechar_pedido', v_p->>'resumo', v_p->>'itens', v_p->>'rua', v_p->>'numero',
             v_p->>'complemento', v_p->>'bairro', v_p->>'referencia', v_p->>'pagamento', (v_p->>'distancia_km')::numeric, v_p->>'horario');
    update conversas set contexto = contexto - 'fechar_pendente' where id = v_cv.id;
    return jsonb_build_object('acao', 'fechou', 'resultado', v_r);
  end if;

  -- a IA falou em fechar/separar sem criar o pedido, e o cliente pediu algo a mais: a loja confere
  if coalesce(p_saida, '') ~* '(fechad|vou separar|j[aá] (separo|mando|envio|vou separar)|chega (rapidinho|hoje|j[aá])|pedido (confirmado|anotado|registrado))'
     and coalesce((v_cv.contexto->>'chamou_dono_em')::timestamptz, '-infinity') < now() - interval '3 minutes' then
    v_r := whatsapp_atendente_chamar_dono(p_mensagem_id, 'precisa_humano',
             'A atendente disse ao cliente que o pedido está fechado, mas ele NÃO foi criado (o cliente pediu algo a mais depois do resumo). Pedido que estava pronto: '
             || coalesce(v_p->>'itens', '') || ' | ' || coalesce(v_p->>'pagamento', '') || '. Confira e feche o pedido.',
             null, null, null, null, null, null, null, null, null);
    update conversas set contexto = contexto - 'fechar_pendente' where id = v_cv.id;
    return jsonb_build_object('acao', 'avisou_loja');
  end if;
  return null;
end $function$;

revoke all on function public.whatsapp_atendente_fechar_pendente(uuid, text) from public, anon, authenticated;
