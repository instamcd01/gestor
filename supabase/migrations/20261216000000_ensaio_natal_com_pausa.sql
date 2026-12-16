-- Ensaio de Natal funciona mesmo com o robô pausado (dono atendendo / pausa de 12 h no app / pausa do n8n).
-- 1) webhook: com pausa, a mensagem só segue pro preparar se o número tiver ensaio em andamento;
-- 2) preparar: com pausa, roda SÓ o passo do ensaio; se não for do ensaio, continua 'robo_pausado' (IA não responde).
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.whatsapp_receber_webhook'::regproc);
  n := replace(d,
$a$                    and coalesce(cv.estado, '') <> 'atendente'
                    and coalesce((cv.contexto->>'robo_pausado_ate')::timestamptz, '-infinity') < now());$a$,
$b$                    and ((coalesce(cv.estado, '') <> 'atendente'
                          and coalesce((cv.contexto->>'robo_pausado_ate')::timestamptz, '-infinity') < now())
                         or exists (select 1 from public.ensaio_natal en where en.conversa_id = cv.id
                                     and en.status in ('convidado', 'aguardando_foto', 'aguardando_nome'))));$b$);
  if n = d then raise exception 'webhook: trecho não encontrado'; end if;
  execute n;

  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  n := replace(d,
$a$     or coalesce((v_cv.contexto->>'robo_pausado_ate')::timestamptz, '-infinity') >= now() then
    return jsonb_build_object('seguir', false, 'motivo', 'robo_pausado');$a$,
$b$     or coalesce((v_cv.contexto->>'robo_pausado_ate')::timestamptz, '-infinity') >= now() then
    return jsonb_build_object('seguir', false, 'motivo', coalesce(public._ensaio_natal_interceptar(v_cv.id), 'robo_pausado'));$b$);
  if n = d then raise exception 'preparar: trecho não encontrado'; end if;
  execute n;
end $$;
