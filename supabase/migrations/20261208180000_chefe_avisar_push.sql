-- Chefe de gabinete avisa pelo push do Gestor (Lucas escolheu em 08/12/2026; a Meta segura o modelo do WhatsApp).
-- Tipo novo 'chefe_resumo': só dono e gerente recebem e leem, porque o texto mostra lucro.

alter policy notificacoes_empresa_le on public.notificacoes using (
  empresa_id = get_empresa_id() and (tipo <> all (array['despesa_vencendo', 'despesa_vencida', 'avaliacao_recebida', 'disputa_recebida', 'sync_falhou', 'custo_alterado', 'resultado_ajuste_preco', 'chefe_resumo'])
    or get_papel() = any (array['dono', 'gerente'])));
alter policy notificacoes_empresa_deleta on public.notificacoes using (
  empresa_id = get_empresa_id() and (tipo <> all (array['despesa_vencendo', 'despesa_vencida', 'avaliacao_recebida', 'disputa_recebida', 'sync_falhou', 'custo_alterado', 'resultado_ajuste_preco', 'chefe_resumo'])
    or get_papel() = any (array['dono', 'gerente'])));
alter policy notificacoes_empresa_marca_lida on public.notificacoes using (
  empresa_id = get_empresa_id() and (tipo <> all (array['despesa_vencendo', 'despesa_vencida', 'avaliacao_recebida', 'disputa_recebida', 'sync_falhou', 'custo_alterado', 'resultado_ajuste_preco', 'chefe_resumo'])
    or get_papel() = any (array['dono', 'gerente'])));

-- push só pros gestores: soma o tipo na lista que já existe, sem reescrever o resto da função
do $do$
declare d text; n text;
begin
  select pg_get_functiondef('public.notificar_push_notificacao()'::regprocedure) into d;
  if d not like '%''chefe_resumo''%' then
    n := replace(d, '''social_erro'']', '''social_erro'', ''chefe_resumo'']');
    if n = d then raise exception 'lista de tipos restritos não encontrada'; end if;
    execute n;
  end if;
end $do$;

create or replace function public.chefe_avisar(p_chave text, p_titulo text, p_mensagem text)
returns text
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_emp uuid;
  v_id uuid := gen_random_uuid();
begin
  -- a trava da linha impede 2 avisos se 2 rodadas chegarem juntas
  select a.empresa_id into v_emp from public.chefe_acesso a
  where a.ativo and a.chave_hash = encode(extensions.digest(coalesce(p_chave, ''), 'sha256'), 'hex')
  for update;
  if v_emp is null then
    raise exception 'acesso negado' using errcode = '42501';
  end if;
  if coalesce(trim(p_mensagem), '') = '' then
    raise exception 'falta a mensagem' using errcode = '22023';
  end if;
  if exists (select 1 from public.notificacoes n where n.empresa_id = v_emp and n.tipo = 'chefe_resumo'
             and n.created_at >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo')) then
    return 'ja_avisado_hoje';
  end if;
  -- o toque no push só leva tipo e entidade_id: aponta pra própria notificação pro app abrir o texto inteiro
  insert into public.notificacoes (id, entidade_tipo, entidade_id, empresa_id, tipo, titulo, mensagem)
  values (v_id, 'notificacao', v_id, v_emp, 'chefe_resumo', left(coalesce(nullif(trim(p_titulo), ''), 'Chefe de gabinete'), 120), left(p_mensagem, 1500));
  return 'ok';
end;
$function$;
revoke all on function public.chefe_avisar(text, text, text) from public, authenticated;
grant execute on function public.chefe_avisar(text, text, text) to anon;
