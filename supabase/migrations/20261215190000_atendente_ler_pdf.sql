-- 15/12 (Anne): receita em PDF não era lida (só foto/áudio) e a IA inventou remédios.
-- PDF passa pelo mesmo caminho da foto (n8n "Preparar foto" → "Ler foto" com o arquivo).
create or replace function public.whatsapp_atendente_midia(p_mensagem_id uuid)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  -- 29/10: foto também (receita, embalagem, print, comprovante) vira texto
  -- antes do atendente responder. 'transcrever' = áudio, 'ler' = imagem ou PDF (15/12).
  select jsonb_build_object(
    'transcrever', m.tipo in ('audio', 'voice') and m.transcricao is null
                   and (coalesce(m.metadata->'whatsapp'->'audio'->>'id', m.metadata->'whatsapp'->'voice'->>'id', 'x') <> 'x'
                        or m.metadata->'whatsapp'->'audio'->>'b64_teste' is not null),
    'ler', (m.tipo = 'image' and m.transcricao is null
            and (coalesce(m.metadata->'whatsapp'->'image'->>'id', 'x') <> 'x'
                 or m.metadata->'whatsapp'->'image'->>'b64_teste' is not null))
           or (m.tipo = 'document' and m.transcricao is null and m.direcao = 'incoming'
               and lower(coalesce(m.metadata->'whatsapp'->'document'->>'mime_type', '')) = 'application/pdf'
               and coalesce(m.metadata->'whatsapp'->'document'->>'id', 'x') <> 'x'
               and public._whatsapp_nao_atender(cv.empresa_id, cv.telefone) is null),
    'tipo', case when m.tipo = 'image' then 'imagem' when m.tipo = 'document' then 'pdf' else 'audio' end,
    'mime', coalesce(m.metadata->'whatsapp'->'image'->>'mime_type', m.metadata->'whatsapp'->'audio'->>'mime_type', m.metadata->'whatsapp'->'voice'->>'mime_type', m.metadata->'whatsapp'->'document'->>'mime_type'),
    'legenda', coalesce(m.metadata->'whatsapp'->'image'->>'caption', m.metadata->'whatsapp'->'document'->>'caption'),
    'media_id', coalesce(m.metadata->'whatsapp'->'audio'->>'id', m.metadata->'whatsapp'->'voice'->>'id', m.metadata->'whatsapp'->'image'->>'id', m.metadata->'whatsapp'->'document'->>'id'),
    'b64_teste', coalesce(m.metadata->'whatsapp'->'audio'->>'b64_teste', m.metadata->'whatsapp'->'image'->>'b64_teste'),
    'access_token', coalesce(ew.access_token, ''))
  from mensagens m
  join conversas cv on cv.id = m.conversa_id
  left join empresa_whatsapp ew on ew.empresa_id = cv.empresa_id and ew.status <> 'desconectado'
  where m.id = p_mensagem_id;
$function$;

create or replace function public.whatsapp_atendente_salvar_transcricao(p_mensagem_id uuid, p_texto text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_ok boolean;
begin
  if coalesce(trim(p_texto), '') = '' then return jsonb_build_object('ok', false); end if;
  update mensagens set transcricao = trim(p_texto),
    conteudo = case when tipo = 'image'
      then '[foto] ' || trim(p_texto)
           || coalesce(E'\nLegenda do cliente: ' || nullif(trim(metadata->'whatsapp'->'image'->>'caption'), ''), '')
      when tipo = 'document'
      then '[pdf] ' || trim(p_texto)
           || coalesce(E'\nLegenda do cliente: ' || nullif(trim(metadata->'whatsapp'->'document'->>'caption'), ''), '')
      else '[áudio] ' || trim(p_texto) end
  where id = p_mensagem_id and tipo in ('audio', 'voice', 'image', 'document');
  v_ok := found;
  if v_ok and exists (select 1 from mensagens where id = p_mensagem_id and tipo = 'image') then
    begin perform _atendente_comprovante(p_mensagem_id, p_texto);
    exception when others then raise warning 'comprovante: %', sqlerrm; end;
  end if;
  return jsonb_build_object('ok', v_ok);
end $function$;

-- Texto que chega junto do PDF ("Vocês têm esses?") espera a leitura, como já acontece com foto.
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  n := replace(d, $a$and pm.tipo in ('image', 'audio', 'voice') and pm.transcricao is null$a$,
                  $b$and pm.tipo in ('image', 'audio', 'voice', 'document') and pm.transcricao is null$b$);
  n := replace(n, $a$v_e_midia := v_msg.tipo in ('image', 'audio', 'voice');$a$,
                  $b$v_e_midia := v_msg.tipo in ('image', 'audio', 'voice', 'document');$b$);
  if position($x$'voice', 'document') and pm.transcricao$x$ in n) = 0
     or position($x$v_msg.tipo in ('image', 'audio', 'voice', 'document')$x$ in n) = 0 then
    raise exception 'trechos de mídia pendente não encontrados em whatsapp_atendente_preparar';
  end if;
  execute n;
end $mig$;
