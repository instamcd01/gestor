-- Ensaio grátis: segurar o envio quando alguém marca 'revisar' durante a geração (Lucas, 19/12: Fabiana mandou
-- 3 fotos de 2 gatos; o robô pegou a do Vitor e ela respondeu o nome "Valentina"). Com status 'revisar' o
-- resultado é guardado, a loja recebe aviso e nada vai pro cliente. Para mandar depois: chamar de novo com o
-- status em 'gerando' (ou gerar de novo com status na_fila e tentativas 0).
create or replace function public.ensaio_natal_concluir(p_id uuid, p_path text, p_link text, p_erro text DEFAULT NULL::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if v.status = 'revisar' then
    update ensaio_natal set resultado_path = p_path, gerado_em = now(), erro = p_erro, updated_at = now(),
      resultados = coalesce(resultados, '{}'::jsonb) || jsonb_build_object('segurado_link', p_link)
     where id = p_id;
    insert into notificacoes (empresa_id, tipo, titulo, mensagem)
    values (v.empresa_id, 'whatsapp_atendimento', '🎄 Ensaio segurado pra revisão',
            coalesce(v.pet_nome, 'pet') || ' (…' || right(v.telefone, 4) || '): foto pronta e NÃO enviada. ' || coalesce(p_link, p_erro, ''));
    return jsonb_build_object('ok', true, 'status', 'revisar');
  end if;
  if p_erro is not null then
    update ensaio_natal set erro = p_erro, updated_at = now(),
      status = case when tentativas >= 3 then 'erro' else 'na_fila' end where id = p_id;
    if v.tentativas >= 3 then
      perform registrar_alerta_sistema('Ensaio de Natal falhou',
        'Não consegui gerar a foto de ' || coalesce(v.pet_nome, 'pet') || ' (' || right(v.telefone, 4) || '): ' || left(p_erro, 200)
        || '. O cliente foi avisado. Pra tentar de novo: status na_fila e tentativas 0.');
      perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, _ensaio_natal_texto(
        'Tive um probleminha pra fazer a foto de Natal ' || case when v.pet_nome is null then 'do seu pet' else 'de *' || v.pet_nome || '*' end
        || E' 😕\n\nJá passei pra equipe e te mando aqui assim que ficar pronta 🎄'));
    end if;
    return jsonb_build_object('ok', true, 'status', 'erro');
  end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_path, gerado_em = now(), enviado_em = now(), erro = null, updated_at = now()
   where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
    'image', jsonb_build_object('link', p_link, 'caption',
      '🎄 Feliz Natal, ' || coalesce(v.pet_nome, '') || E'! Presente da Delivery Pet 🦊🧡\n\nSe postar, marca a gente: *@deliverypetrj* 📸')));
  if v.tipo = 'gratis' and now() < timestamptz '2026-12-23 23:59:00-03' and _ensaio_natal_oferta_liberada(v.telefone) then
    perform _ensaio_natal_enviar_oferta(v.empresa_id, v.conversa_id, v.telefone, v.pet_nome, 60);
  end if;
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $function$;
