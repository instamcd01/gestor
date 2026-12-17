-- 17/12: fotos PAGAS também podem ficar seguras pra o Lucas ver antes de irem pro cliente.
-- Segurar um cliente: insert into ensaio_natal_vigia (chave, em) values ('segurar_tel_<últimos 9 dígitos>', now());
-- O robô grava as fotos e deixa em status 'revisar' (resultados = {paths, links}); select ensaio_natal_liberar_pago('<id>') entrega.
create or replace function public.ensaio_natal_concluir_pago(p_id uuid, p_paths text[], p_links text[], p_erro text default null)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found or v.tipo not in ('avulsa', 'pacote', 'completo') then return jsonb_build_object('ok', false); end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('💰 Ensaio de Natal PAGO falhou (cliente pagou!)',
        'Não consegui gerar as fotos de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || ', R$ '
        || replace(to_char(coalesce(v.valor, 0), 'FM990.00'), '.', ',') || '): ' || left(p_erro, 200)
        || '. O cliente foi avisado. Pra tentar de novo: status na_fila e tentativas 0.');
      perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
        'Tive um probleminha pra fazer as fotos ' || case when v.pet_nome is null then 'do seu pet' else 'de *' || v.pet_nome || '*' end
        || E' 😕\n\nSeu pagamento está certinho aqui. Já passei pra equipe e te mando as fotos assim que ficarem prontas 🎄'));
    end if;
    return jsonb_build_object('ok', true, 'status', 'erro');
  end if;
  if exists (select 1 from ensaio_natal_vigia where chave = 'segurar_tel_' || right(regexp_replace(v.telefone, '\D', '', 'g'), 9)) then
    update ensaio_natal set status = 'revisar', resultado_path = p_paths[1],
           resultados = jsonb_build_object('paths', to_jsonb(p_paths), 'links', to_jsonb(p_links)),
           gerado_em = now(), erro = null, updated_at = now() where id = p_id;
    return jsonb_build_object('ok', true, 'status', 'revisar');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_paths[1], resultados = to_jsonb(p_paths),
         gerado_em = now(), enviado_em = now(), erro = null, updated_at = now() where id = p_id;
  perform public._ensaio_natal_entregar_pago(v, p_links);
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $function$;

create or replace function public._ensaio_natal_entregar_pago(v ensaio_natal, p_links text[])
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare i int;
begin
  for i in 1 .. coalesce(array_length(p_links, 1), 0) loop
    perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', p_links[i])));
  end loop;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
    '🎄 Prontinho! Feliz Natal pra você e pra *' || coalesce(v.pet_nome, 'seu pet') || E'*!\n\nObrigado por fazer o ensaio com a Delivery Pet 🧡'), 5);
end $function$;

create or replace function public.ensaio_natal_liberar_pago(p_id uuid)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; v_links text[];
begin
  select * into v from ensaio_natal where id = p_id and tipo in ('avulsa', 'pacote', 'completo') and status = 'revisar' for update;
  if not found then return jsonb_build_object('ok', false); end if;
  select array_agg(x order by o) into v_links from jsonb_array_elements_text(v.resultados->'links') with ordinality t(x, o);
  update ensaio_natal set status = 'enviado', enviado_em = now(), resultados = v.resultados->'paths', updated_at = now() where id = p_id;
  perform public._ensaio_natal_entregar_pago(v, v_links);
  return jsonb_build_object('ok', true, 'fotos', coalesce(array_length(v_links, 1), 0));
end $function$;
revoke execute on function public.ensaio_natal_liberar_pago(uuid) from anon, authenticated;
revoke execute on function public._ensaio_natal_entregar_pago(ensaio_natal, text[]) from anon, authenticated;
