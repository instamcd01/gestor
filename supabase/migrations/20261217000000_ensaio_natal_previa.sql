-- Ensaio de Natal: PRÉVIA antes de cobrar (Lucas aprovou 16/12).
-- Quem pede o ensaio sem pedido na loja (lead do anúncio, "ENSAIO") não recebe mais a lista de preços direto:
--   1) manda 1 foto do pet + nome → tipo 'previa' (1 por telefone), mesma coleta da grátis
--   2) o robô gera a cena da lareira: versão LIMPA (alta, moldura paga) guardada + PRÉVIA (baixa, marca d'água) enviada
--   3) logo depois vai a oferta (lista); escolhendo "Pra <pet>", o pago usa a mesma foto e a lareira da prévia é
--      entregue em alta sem gerar de novo (avulsa lareira = entrega direta; pacotes = lareira reaproveitada + as outras).
-- Quem já tem a grátis ou a prévia e manda "ensaio" de novo recebe a oferta de novo (antes ficava sem resposta do ensaio).

alter table ensaio_natal drop constraint ensaio_natal_tipo_check;
alter table ensaio_natal add constraint ensaio_natal_tipo_check check (tipo = any (array['gratis', 'previa', 'avulsa', 'pacote', 'completo']));
alter table ensaio_natal add column if not exists origem_id uuid references ensaio_natal(id) on delete set null;
create unique index if not exists ensaio_natal_1_previa_por_cliente on ensaio_natal (empresa_id, right(telefone, 9)) where tipo = 'previa';

-- convite da prévia (sem pedido na loja)
create or replace function public._ensaio_natal_convite_previa(p_empresa uuid, p_conversa uuid, p_tel text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_link text := _ensaio_natal_exemplo_link();
begin
  perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, _ensaio_natal_texto(
    E'🎄 *Ensaio de Natal do seu pet*: retrato de estúdio feito a partir de 1 foto dele — dá até pra sair *com você e a família* junto, como no exemplo abaixo.\n\n' ||
    E'Quer ver como fica *antes de pagar*? Me manda *1 foto do seu pet* (de frente e bem iluminada, dá pra ver bem o rostinho) e o *nome* dele, que eu te mando uma *prévia grátis* em minutos 🐾'));
  if v_link is not null then
    perform _ensaio_natal_enviar(p_empresa, p_conversa, p_tel, jsonb_build_object('type', 'image',
      'image', jsonb_build_object('link', v_link, 'caption', 'Os 6 cenários do Ensaio de Natal 🎄')), 4);
  end if;
end $function$;

-- robô entrega a prévia: manda a prévia (marca d'água) e guarda a limpa pra quando pagar
create or replace function public.ensaio_natal_concluir_previa(p_id uuid, p_path text, p_link text, p_limpa_path text, p_limpa_link text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'previa' for update;
  if not found then return jsonb_build_object('ok', false); end if;
  update ensaio_natal set status = 'enviado', resultado_path = p_path,
         resultados = jsonb_build_object('limpa_path', p_limpa_path, 'limpa_link', p_limpa_link),
         gerado_em = now(), enviado_em = now(), erro = null, updated_at = now() where id = p_id;
  perform _ensaio_natal_enviar(v.empresa_id, v.conversa_id, v.telefone, jsonb_build_object('type', 'image',
    'image', jsonb_build_object('link', p_link, 'caption',
      'Olha a prévia de *' || coalesce(v.pet_nome, 'seu pet') || E'* 😍🎄\n\n' ||
      E'Ela vai com marca d\'água e em baixa. A foto de verdade sai *em alta e sem marca*, e dá pra fazer outros cenários — até *com você e a família*.')));
  if now() < timestamptz '2026-12-23 23:59:00-03' then
    perform _ensaio_natal_enviar_oferta(v.empresa_id, v.conversa_id, v.telefone, v.pet_nome, 8);
  end if;
  return jsonb_build_object('ok', true, 'status', 'enviado');
end $function$;

-- fila do robô: pagos primeiro; devolve a lareira da prévia pra reaproveitar.
-- Prévia só sai pro robô novo (p_previa = true): o robô antigo trataria 'previa' como paga e mandaria a foto limpa.
drop function if exists public.ensaio_natal_proximo();
create or replace function public.ensaio_natal_proximo(p_previa boolean default false)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; o ensaio_natal%rowtype; v_reuso jsonb;
begin
  insert into ensaio_natal_vigia (chave, em) values ('robo_visto', now())
    on conflict (chave) do update set em = excluded.em;
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and tentativas < 3
     and updated_at < now() - case when tipo = 'completo' then interval '45 minutes' else interval '15 minutes' end;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and (not _ensaio_natal_precisa_tutor(tipo, cena) or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
     and (p_previa or tipo <> 'previa')
   order by (tipo in ('gratis', 'previa')), updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  if v.origem_id is not null and (v.tipo in ('pacote', 'completo') or coalesce(v.cena, 'cenario') = 'cenario') then
    select * into o from ensaio_natal where id = v.origem_id and tipo = 'previa' and resultados ? 'limpa_path';
    if found then
      v_reuso := jsonb_build_object('cenario', jsonb_build_object('path', o.resultados->>'limpa_path', 'link', o.resultados->>'limpa_link'));
    end if;
  end if;
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64, 'reuso', v_reuso);
end $function$;

-- só o robô (service_role) chama; anon/authenticated nunca
revoke execute on function public.ensaio_natal_proximo(boolean) from public, anon, authenticated;
revoke execute on function public.ensaio_natal_concluir_previa(uuid, text, text, text, text) from public, anon, authenticated;
revoke execute on function public._ensaio_natal_convite_previa(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.ensaio_natal_proximo(boolean) to service_role;
grant execute on function public.ensaio_natal_concluir_previa(uuid, text, text, text, text) to service_role;

-- trechos das funções longas (o resto fica igual); falha se algum trecho não existir
do $$
declare d text; o text; i int;
  t_gratis text[][] := array[
    -- acha a grátis OU a prévia
    [$a$where empresa_id = v_cv.empresa_id and tipo = 'gratis' and right(telefone, 9) = right(v_tel, 9)
   limit 1;$a$,
     $a$where empresa_id = v_cv.empresa_id and tipo in ('gratis', 'previa') and right(telefone, 9) = right(v_tel, 9)
   order by (tipo = 'previa'), updated_at desc limit 1;$a$],
    -- sem pedido na loja: prévia em vez da lista de preços
    [$a$perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, null, 0);
      return 'ensaio_natal';$a$,
     $a$insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, cena)
      values (v_cv.empresa_id, v_cv.cliente_id, p_conversa, v_tel, 'previa', 'aguardando_foto', 'cenario')
      on conflict do nothing;
      perform _ensaio_natal_convite_previa(v_cv.empresa_id, p_conversa, v_tel);
      return 'ensaio_natal';$a$],
    -- já recebeu grátis/prévia e pede "ensaio" de novo: oferta de novo (se não tem pago em andamento)
    [$a$  if v_e.status = 'convidado' then$a$,
     $a$  if v_e.status = 'enviado' and v_botao is null and v_txt ~ 'foto de natal|ensaio|retrato de natal'
     and not exists (select 1 from ensaio_natal x where x.empresa_id = v_cv.empresa_id and right(x.telefone, 9) = right(v_tel, 9)
                       and x.tipo in ('avulsa', 'pacote', 'completo') and x.status not in ('enviado', 'recusado', 'erro')) then
    perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, v_e.pet_nome, 0);
    return 'ensaio_natal';
  end if;

  if v_e.status = 'convidado' then$a$],
    [$a$else 'Recebi! 🎄 Em alguns minutos te mando o retrato de Natal do(a) *' || initcap(v_nome) || '*' end));$a$,
     $a$else 'Recebi! 🎄 Em alguns minutos te mando ' || case when v_e.tipo = 'previa' then 'a *prévia* do retrato de Natal' else 'o retrato de Natal' end || ' do(a) *' || initcap(v_nome) || '*' end));$a$],
    [$a$else 'Perfeito! 🎄 Em alguns minutos te mando o retrato de Natal do(a) *' || v_nome || '*' end));$a$,
     $a$else 'Perfeito! 🎄 Em alguns minutos te mando ' || case when v_e.tipo = 'previa' then 'a *prévia* do retrato de Natal' else 'o retrato de Natal' end || ' do(a) *' || v_nome || '*' end));$a$]];
  -- "ensaio" mandado de novo enquanto espera a foto não vira nome do pet
  t_nome text[][] := array[[$a$!~ '^(obrigad|valeu|$a$, $a$!~ '^(ensaio|foto de natal|retrato|obrigad|valeu|$a$]];
  t_paga text[][] := array[
    [$a$and tipo = 'gratis' limit 1;$a$,
     $a$and tipo in ('gratis', 'previa') and foto_media_id is not null order by updated_at desc limit 1;$a$],
    [$a$update ensaio_natal set status = 'aguardando_pix', pet_nome = g.pet_nome, foto_media_id = g.foto_media_id,$a$,
     $a$update ensaio_natal set status = 'aguardando_pix', pet_nome = g.pet_nome, foto_media_id = g.foto_media_id,
        origem_id = case when g.tipo = 'previa' then g.id end,$a$]];
begin
  d := pg_get_functiondef('public._ensaio_natal_interceptar_gratis(uuid)'::regprocedure);
  for i in 1 .. array_length(t_gratis, 1) loop
    o := d; d := replace(d, t_gratis[i][1], t_gratis[i][2]);
    if d = o then raise exception 'ensaio prévia: trecho % não encontrado em _ensaio_natal_interceptar_gratis', i; end if;
  end loop;
  o := d; d := replace(d, t_nome[1][1], t_nome[1][2]);
  if d = o then raise exception 'ensaio prévia: filtro de nome não encontrado em _ensaio_natal_interceptar_gratis'; end if;
  execute d;
  d := pg_get_functiondef('public._ensaio_natal_paga_interceptar(uuid)'::regprocedure);
  o := d; d := replace(d, t_nome[1][1], t_nome[1][2]);
  if d = o then raise exception 'ensaio prévia: filtro de nome não encontrado em _ensaio_natal_paga_interceptar'; end if;
  for i in 1 .. array_length(t_paga, 1) loop
    o := d; d := replace(d, t_paga[i][1], t_paga[i][2]);
    if d = o then raise exception 'ensaio prévia: trecho % não encontrado em _ensaio_natal_paga_interceptar', i; end if;
  end loop;
  execute d;
  -- foto paga nunca sai por uma linha de prévia
  d := pg_get_functiondef('public.ensaio_natal_concluir_pago(uuid, text[], text[], text)'::regprocedure);
  o := d; d := replace(d, $a$if not found or v.tipo = 'gratis' then$a$, $a$if not found or v.tipo not in ('avulsa', 'pacote', 'completo') then$a$);
  if d = o then raise exception 'ensaio prévia: trava não encontrada em ensaio_natal_concluir_pago'; end if;
  execute d;
end $$;
