-- 17/12: prévia pode ficar SEGURA pra o Lucas ver antes de ir pro cliente.
-- Segurar: insert into ensaio_natal_vigia (chave, em) values ('segurar_previa_<id>', now());
-- O robô grava tudo e deixa em status 'revisar'; select ensaio_natal_liberar_previa('<id>') envia.
create or replace function public.ensaio_natal_concluir_previa(p_id uuid, p_path text, p_link text, p_limpa_path text, p_limpa_link text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'previa' for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if exists (select 1 from ensaio_natal_vigia where chave = 'segurar_previa_' || p_id) then
    update ensaio_natal set status = 'revisar', resultado_path = p_path,
           resultados = jsonb_build_object('limpa_path', p_limpa_path, 'limpa_link', p_limpa_link, 'previa_link', p_link),
           gerado_em = now(), erro = null, updated_at = now() where id = p_id;
    return jsonb_build_object('ok', true, 'status', 'revisar');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_path,
         resultados = jsonb_build_object('limpa_path', p_limpa_path, 'limpa_link', p_limpa_link),
         gerado_em = now(), enviado_em = now(), erro = null, updated_at = now() where id = p_id;
  perform public._ensaio_natal_enviar_previa(v, p_link);
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $function$;

create or replace function public._ensaio_natal_enviar_previa(v ensaio_natal, p_link text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
begin
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
    'image', jsonb_build_object('link', p_link, 'caption',
      'Olha a prévia de *' || coalesce(v.pet_nome, 'seu pet') || E'* 😍🎄\n\n' ||
      E'Ela vai com marca d\'água e em baixa. A foto de verdade sai *em alta e sem marca*, e dá pra fazer outros cenários — até *com você e a família*.')));
  if now() < timestamptz '2026-12-23 23:59:00-03' then
    perform _ensaio_natal_enviar_oferta(v.empresa_id, v.conversa_id, v.telefone, v.pet_nome, 8);
  end if;
end $function$;

create or replace function public.ensaio_natal_liberar_previa(p_id uuid)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'previa' and status = 'revisar' for update;
  if not found then return jsonb_build_object('ok', false); end if;
  update ensaio_natal set status = 'enviado', enviado_em = now(), resultados = resultados - 'previa_link', updated_at = now() where id = p_id;
  delete from ensaio_natal_vigia where chave = 'segurar_previa_' || p_id;
  perform public._ensaio_natal_enviar_previa(v, v.resultados->>'previa_link');
  return jsonb_build_object('ok', true);
end $function$;
revoke execute on function public.ensaio_natal_liberar_previa(uuid) from anon, authenticated;
revoke execute on function public._ensaio_natal_enviar_previa(ensaio_natal, text) from anon, authenticated;
