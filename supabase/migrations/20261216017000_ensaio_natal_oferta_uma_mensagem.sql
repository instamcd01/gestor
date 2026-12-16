-- Ensaio de Natal (16/12, Lucas): quem manda "ensaio" sem pedido recebia 3 mensagens (foto de exemplo, lista e um
-- texto do presente que chegava por último). Agora: 1 lista com o texto do Lucas + a foto de exemplo logo abaixo.

create or replace function public._ensaio_natal_oferta(p_pet text)
 returns jsonb
 language sql
 immutable
as $function$
  select jsonb_build_object('type', 'interactive', 'interactive', jsonb_build_object('type', 'list',
    'body', jsonb_build_object('text',
      case when p_pet is not null then
        'Gostou? 😍 Agora dá pra fazer um *ensaio de estúdio* de *' || p_pet || E'* — inclusive *com você e a família* junto, como no exemplo abaixo.\n\nVocê recebe em minutos.\n\nEscolhe aqui embaixo 👇'
      else
        E'🎄 *Ensaio de Natal do seu pet*: retrato de estúdio feito a partir de 1 foto dele — dá até pra sair *com você e a família* junto, como no exemplo abaixo.\n\nVocê recebe em minutos.\n\n🎁 Quem pede na Delivery Pet ganha 1 de presente.\n\nEscolhe aqui embaixo 👇'
      end),
    'action', jsonb_build_object('button', 'Ver opções', 'sections', jsonb_build_array(jsonb_build_object(
      'title', 'Ensaio de Natal',
      'rows', jsonb_build_array(
        jsonb_build_object('id', 'ensaio_pacote', 'title', 'Pacote 3 fotos R$ 19,90', 'description', 'Com a família + lareira + Papai Noel (sai R$ 6,63 cada)'),
        jsonb_build_object('id', 'ensaio_avulsa_tutor', 'title', 'Com a família R$ 9,90', 'description', '1 foto: você (ou a família) junto com o pet'),
        jsonb_build_object('id', 'ensaio_avulsa_cenario', 'title', 'Lareira R$ 9,90', 'description', '1 foto: retrato de estúdio na lareira'),
        jsonb_build_object('id', 'ensaio_avulsa_noel', 'title', 'Papai Noel R$ 9,90', 'description', '1 foto: o pet com o Papai Noel'),
        jsonb_build_object('id', 'ensaio_nao_paga', 'title', 'Não, obrigado')))))));
$function$;

-- lista primeiro, foto de exemplo 4 s depois (fica "abaixo")
create or replace function public._ensaio_natal_enviar_oferta(p_empresa uuid, p_conversa uuid, p_tel text, p_pet text, p_atraso integer default 0)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_link text := _ensaio_natal_exemplo_link();
begin
  perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, _ensaio_natal_oferta(p_pet), p_atraso);
  if v_link is not null then
    perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v_link, 'caption', 'Exemplo do ensaio com a família 🎄')), p_atraso + 4);
  end if;
end $function$;

-- tira o texto separado do "presente" (agora está dentro da lista)
do $$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('public._ensaio_natal_interceptar_gratis(uuid)'::regprocedure);
  v_novo := regexp_replace(v_def,
    'perform _ensaio_natal_enviar\(v_cv\.empresa_id, p_conversa, v_tel, _ensaio_natal_texto\(\s*E''🎄 O retrato de Natal do seu pet é \*presente\*.*?comprar o ensaio\* agora mesmo 👇''\)\);\s*perform _ensaio_natal_enviar_oferta\(v_cv\.empresa_id, p_conversa, v_tel, null, 2\);',
    'perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, null, 0);');
  if v_novo = v_def then raise exception 'trecho do presente não encontrado em _ensaio_natal_interceptar_gratis'; end if;
  execute v_novo;
end $$;
