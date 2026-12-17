-- 17/12: prévia com a pessoa (cena tutor) — Lucas pediu pra Claudete uma prévia dela com o pet.
-- proximo devolve o pedido especial também na prévia com pessoa; o reaproveitamento da prévia limpa usa a cena dela.
create or replace function public.ensaio_natal_proximo(p_previa boolean default false)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype; o ensaio_natal%rowtype; v_reuso jsonb; v_pe text;
begin
  insert into ensaio_natal_vigia (chave, em) values ('robo_visto', now())
    on conflict (chave) do update set em = excluded.em;
  if p_previa then
    insert into ensaio_natal_vigia (chave, em) values ('robo_previa', now())
      on conflict (chave) do update set em = excluded.em;
  end if;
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
  if v.origem_id is not null then
    select * into o from ensaio_natal where id = v.origem_id and tipo = 'previa' and resultados ? 'limpa_path';
    if found and (v.tipo in ('pacote', 'completo') or coalesce(v.cena, 'cenario') = coalesce(o.cena, 'cenario')) then
      v_reuso := jsonb_build_object(coalesce(o.cena, 'cenario'), jsonb_build_object('path', o.resultados->>'limpa_path', 'link', o.resultados->>'limpa_link'));
    end if;
  end if;
  -- pedido especial pode ter sido escrito antes de existir a linha paga (na prévia): pega o mais recente do telefone
  v_pe := coalesce(v.pedido_especial, (select e2.pedido_especial from ensaio_natal e2
            where e2.empresa_id = v.empresa_id and right(e2.telefone, 9) = right(v.telefone, 9)
              and e2.pedido_especial is not null and e2.updated_at > now() - interval '3 days'
            order by e2.updated_at desc limit 1));
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64, 'reuso', v_reuso,
    'pedido_especial', case when v.tipo in ('avulsa', 'pacote', 'completo') or (v.tipo = 'previa' and v.cena = 'tutor') then v_pe end);
end $function$;

-- 1 prévia automática por cliente continua; a prévia com a pessoa (feita a pedido) fica fora da trava.
drop index if exists public.ensaio_natal_1_previa_por_cliente;
create unique index ensaio_natal_1_previa_por_cliente on public.ensaio_natal (empresa_id, right(telefone, 9))
  where tipo = 'previa' and coalesce(cena, 'cenario') <> 'tutor';
