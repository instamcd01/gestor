-- 17/12 (fluxo automático das 3 prévias, simulação): a cliente manda foto do pet + selfie + nome.
-- 1) A 2ª foto (selfie) chegava com a prévia esperando o nome → nenhum interceptor pegava → caía no atendente da loja.
--    Agora a imagem é absorvida em silêncio (o gatilho ensaio_natal_auto acha a selfie quando o nome chega).
-- 2) "te mando a *prévia*" → "as *3 prévias*" (volta ao texto antigo se o automático for desligado).
create or replace function public._ensaio_natal_interceptar(p_conversa uuid)
 returns text language plpgsql security definer set search_path to 'public'
as $function$
declare g text := public._ensaio_natal_manual_guarda(p_conversa); v text;
begin
  if g = 'loja' then return null; end if;
  if g is not null then return g; end if;
  v := coalesce(public._ensaio_natal_paga_interceptar(p_conversa), public._ensaio_natal_interceptar_gratis(p_conversa),
                public._ensaio_natal_lembrar(p_conversa));
  if v is null
     and exists (select 1 from ensaio_natal e where e.conversa_id = p_conversa and e.tipo = 'previa'
                    and e.status in ('aguardando_foto', 'aguardando_nome') and e.updated_at > now() - interval '1 day')
     and (select m.tipo from mensagens m where m.conversa_id = p_conversa and m.direcao = 'incoming'
           order by m.created_at desc limit 1) = 'image' then
    return 'ensaio_natal';
  end if;
  return v;
end $function$;

do $do$
declare f text;
begin
  f := pg_get_functiondef('public._ensaio_natal_interceptar_gratis'::regproc);
  if position('as *3 prévias*' in f) = 0 then
    f := replace(f, $a$'a *prévia* do retrato de Natal'$a$,
      $a$case when exists (select 1 from ensaio_natal_vigia where chave = 'auto3_desligado') then 'a *prévia* do retrato de Natal' else 'as *3 prévias* do Ensaio de Natal' end$a$);
    if position('as *3 prévias*' in f) = 0 then raise exception 'texto da prévia não encaixou'; end if;
    execute f;
  end if;
end $do$;
