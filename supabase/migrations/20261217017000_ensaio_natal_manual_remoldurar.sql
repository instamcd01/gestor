-- Ensaio manual: tirar o texto "Feliz Natal! com amor, …" ou trocar o nome numa foto (Lucas, 17/12).
-- O robô agora guarda a foto crua (fotos[est].bruta_path). O Gestor pede a troca em resultados.remoldurar[est];
-- o robô refaz a moldura a partir da crua e sobrescreve limpa/prévia. NÃO mexe no status (vale também pra
-- ensaio já cobrado ou entregue).

create or replace function public.ensaio_natal_manual_remoldurar(p_id uuid, p_estilo text, p_nome text default null, p_sem_texto boolean default false)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal where id = p_id and tipo = 'manual' and empresa_id = get_empresa_id() for update;
  if not found then raise exception 'ensaio não encontrado'; end if;
  if coalesce(v.resultados->'fotos'->p_estilo->>'bruta_path', '') = '' then
    raise exception 'Essa foto foi gerada antes da opção de editar o texto. Peça ao Claude pra buscar a original no Flow.';
  end if;
  if not coalesce(p_sem_texto, false) and coalesce(trim(p_nome), '') = '' then raise exception 'Escreva o nome'; end if;
  update ensaio_natal set updated_at = now(),
         resultados = jsonb_set(coalesce(resultados, '{}'), array['remoldurar', p_estilo],
                        jsonb_build_object('nome', nullif(trim(coalesce(p_nome, '')), ''), 'sem_texto', coalesce(p_sem_texto, false), 'pedido_em', now()))
   where id = p_id;
  return jsonb_build_object('ok', true);
end $function$;
revoke all on function public.ensaio_natal_manual_remoldurar(uuid, text, text, boolean) from public, anon;
grant execute on function public.ensaio_natal_manual_remoldurar(uuid, text, text, boolean) to authenticated;

-- robô: pega um ensaio com troca de texto pendente (trava 5 min pra não pegar duas vezes)
create or replace function public.ensaio_natal_manual_remoldurar_proximo()
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v ensaio_natal%rowtype;
begin
  select * into v from ensaio_natal
   where tipo = 'manual' and resultados ? 'remoldurar' and resultados->'remoldurar' <> '{}'::jsonb
     and coalesce((resultados->>'remoldurar_em')::timestamptz, 'epoch') < now() - interval '5 minutes'
   order by updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set resultados = jsonb_set(resultados, '{remoldurar_em}', to_jsonb(now())) where id = v.id;
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'pet_nome', v.pet_nome,
    'tarefas', v.resultados->'remoldurar', 'fotos', v.resultados->'fotos');
end $function$;

-- robô: grava a foto refeita (junta com os dados da foto) e tira a tarefa da lista
create or replace function public.ensaio_natal_manual_remoldurar_feito(p_id uuid, p_estilo text, p_dados jsonb)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare r jsonb;
begin
  select resultados into r from ensaio_natal where id = p_id and tipo = 'manual' for update;
  if not found then return; end if;
  if p_dados is not null then
    r := jsonb_set(r, array['fotos', p_estilo], (coalesce(r->'fotos'->p_estilo, '{}') - case when p_dados ? 'limpa_link' then 'erro_texto' else '' end)
                                              || p_dados || jsonb_build_object('em', now()));
  end if;
  r := jsonb_set(r, '{remoldurar}', coalesce(r->'remoldurar', '{}') - p_estilo);
  if r->'remoldurar' = '{}'::jsonb then r := r - 'remoldurar' - 'remoldurar_em'; end if;
  update ensaio_natal set resultados = r, updated_at = now() where id = p_id;
end $function$;
revoke all on function public.ensaio_natal_manual_remoldurar_proximo() from public, anon, authenticated;
revoke all on function public.ensaio_natal_manual_remoldurar_feito(uuid, text, jsonb) from public, anon, authenticated;
