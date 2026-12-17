-- Ensaio manual com 2 ou mais pets (Lucas, 17/12: clientes têm mais de 1 pet e mandam uma foto de cada).
-- pets_extra = fotos (base64) dos outros pets; a principal continua em foto_b64. O robô sobe todas no Flow
-- e pede todos os animais juntos na mesma cena, cada um com a sua aparência.
alter table ensaio_natal add column if not exists pets_extra jsonb;

drop function if exists public.ensaio_natal_manual_criar(text, text, text, text, text);
create or replace function public.ensaio_natal_manual_criar(p_telefone text, p_pet_nome text, p_foto_b64 text,
  p_tutor_b64 text default null, p_pedido_especial text default null, p_pets_extra text[] default null)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v_emp uuid := get_empresa_id(); v_tel text; v_cv conversas%rowtype; v_cli uuid; v_id uuid; v_est text[]; v_extra jsonb;
begin
  if v_emp is null then raise exception 'sem loja'; end if;
  v_tel := regexp_replace(coalesce(p_telefone, ''), '\D', '', 'g');
  if length(v_tel) in (10, 11) then v_tel := '55' || v_tel; end if;
  if length(v_tel) < 12 then raise exception 'Telefone inválido (use DDD + número)'; end if;
  if coalesce(trim(p_pet_nome), '') = '' then raise exception 'Falta o nome do pet'; end if;
  if coalesce(length(p_foto_b64), 0) < 1000 then raise exception 'Falta a foto do pet'; end if;
  select coalesce(jsonb_agg(x), '[]') into v_extra from unnest(coalesce(p_pets_extra, '{}')) x where length(x) >= 1000;
  if jsonb_array_length(v_extra) > 3 then raise exception 'No máximo 4 pets por ensaio'; end if;
  if jsonb_array_length(v_extra) = 0 then v_extra := null; end if;
  select * into v_cv from conversas where empresa_id = v_emp and right(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), 9) = right(v_tel, 9)
   order by updated_at desc nulls last limit 1;
  if found then v_tel := regexp_replace(v_cv.telefone, '\D', '', 'g'); end if;
  v_cli := coalesce(v_cv.cliente_id, (select id from clientes where empresa_id = v_emp
            and right(regexp_replace(coalesce(telefone, ''), '\D', '', 'g'), 9) = right(v_tel, 9) limit 1));
  v_est := case when coalesce(length(p_tutor_b64), 0) >= 1000
             then array['tutor', 'cenario', 'noel', 'pijama', 'treno', 'gorro']
             else array['cenario', 'noel', 'treno', 'gorro'] end;
  insert into ensaio_natal (empresa_id, cliente_id, conversa_id, telefone, tipo, status, pet_nome, pedido_especial,
                            foto_media_id, foto_b64_media, foto_b64, tutor_media_id, tutor_b64_media, tutor_b64, foto_em, resultados, pets_extra)
  values (v_emp, v_cli, v_cv.id, v_tel, 'manual', 'na_fila', trim(p_pet_nome), nullif(trim(coalesce(p_pedido_especial, '')), ''),
          'manual', 'manual', p_foto_b64,
          case when length(p_tutor_b64) >= 1000 then 'manual' end, case when length(p_tutor_b64) >= 1000 then 'manual' end,
          case when length(p_tutor_b64) >= 1000 then p_tutor_b64 end,
          now(), jsonb_build_object('pendentes', to_jsonb(v_est), 'fotos', '{}'::jsonb,
                                    'qtd_pets', 1 + coalesce(jsonb_array_length(v_extra), 0)), v_extra)
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'tem_conversa', v_cv.id is not null, 'estilos', to_jsonb(v_est));
end $function$;
revoke all on function public.ensaio_natal_manual_criar(text, text, text, text, text, text[]) from public, anon;
grant execute on function public.ensaio_natal_manual_criar(text, text, text, text, text, text[]) to authenticated;

create or replace function public.ensaio_natal_proximo(p_previa boolean default false, p_manual boolean default false)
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
     and updated_at < now() - case when tipo in ('completo', 'manual') then interval '45 minutes' else interval '15 minutes' end;
  select * into v from ensaio_natal where status = 'na_fila'
     and foto_b64 is not null and foto_b64_media = foto_media_id
     and (not _ensaio_natal_precisa_tutor(tipo, cena) or (tutor_b64 is not null and tutor_b64_media = tutor_media_id))
     and (p_previa or tipo <> 'previa') and (p_manual or tipo <> 'manual') and (tipo <> 'manual' or tutor_media_id is null or tutor_b64_media = tutor_media_id)
   order by (tipo in ('gratis', 'previa')), updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  if v.origem_id is not null then
    select * into o from ensaio_natal where id = v.origem_id and tipo = 'previa' and resultados ? 'limpa_path';
    if found and (v.tipo in ('pacote', 'completo') or coalesce(v.cena, 'cenario') = coalesce(o.cena, 'cenario')) then
      v_reuso := jsonb_build_object(coalesce(o.cena, 'cenario'), jsonb_build_object('path', o.resultados->>'limpa_path', 'link', o.resultados->>'limpa_link'));
    end if;
  end if;
  v_pe := coalesce(v.pedido_especial, case when v.tipo <> 'manual' then (select e2.pedido_especial from ensaio_natal e2
            where e2.empresa_id = v.empresa_id and right(e2.telefone, 9) = right(v.telefone, 9)
              and e2.pedido_especial is not null and e2.updated_at > now() - interval '3 days'
            order by e2.updated_at desc limit 1) end);
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'tipo', v.tipo, 'cena', v.cena, 'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64, 'tutor_b64', v.tutor_b64, 'reuso', v_reuso,
    'pendentes', case when v.tipo = 'manual' then v.resultados->'pendentes' end,
    'custom', case when v.tipo = 'manual' then v.resultados->'custom' end,
    'sem_moldura', case when v.tipo = 'manual' then coalesce((v.resultados->>'sem_moldura')::boolean, false) end,
    'pets_extra', case when v.tipo = 'manual' then v.pets_extra end,
    'feitas', case when v.tipo = 'manual' then (select coalesce(jsonb_agg(k), '[]') from jsonb_object_keys(coalesce(v.resultados->'fotos', '{}')) k
                                                where v.resultados->'fotos'->k ? 'limpa_link') end,
    'pedido_especial', case when v.tipo in ('avulsa', 'pacote', 'completo', 'manual') or (v.tipo = 'previa' and v.cena = 'tutor') then v_pe end);
end $function$;
