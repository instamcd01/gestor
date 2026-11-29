-- 29/11: dois problemas achados com a cliente Mariana Meira Rabello.
--
-- 1) whatsapp_cliente_da_loja casava o telefone também no cadastro antigo do
--    Kyte e, por ordem de criação, o Kyte (mais antigo) ganhava da conta
--    de verdade, mesmo já vinculado a ela (pessoa_id). A conversa dela
--    ficava no cadastro Kyte e o Gestor não a mostrava como "falou agora".
--    Agora: segue o vínculo até o cadastro principal e prefere cadastro que
--    não é do histórico Kyte.
--
-- 2) smb_app_state_sync (agenda do celular do WhatsApp Business) criava um
--    cliente para cada contato. Em 27/11 08:00 o WhatsApp ressincronizou a
--    agenda inteira: 5.916 contatos, 5.454 clientes novos sem pedido, e a
--    lista de clientes do app passou de 1000 linhas. Agora a agenda só
--    completa o nome de quem já é cliente; cliente novo nasce quando
--    manda mensagem.

drop function if exists public.whatsapp_cliente_da_loja(uuid, text, text);

create or replace function public.whatsapp_cliente_da_loja(
  p_empresa_id uuid, p_wa_id text, p_nome text, p_criar boolean default true)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_variacoes text[] := public.whatsapp_variacoes_telefone(p_wa_id);
  v_id uuid;
  v_principal uuid;
  v_nome text := nullif(btrim(coalesce(p_nome, '')), '');
begin
  select c.id, p.id into v_id, v_principal
  from public.clientes c
  left join public.clientes p on p.id = c.pessoa_id and p.deleted_at is null
  where c.empresa_id = p_empresa_id
    and c.deleted_at is null
    and (regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g') = any(v_variacoes)
         or regexp_replace(coalesce(c.telefone_kyte, ''), '\D', '', 'g') = any(v_variacoes))
  order by (coalesce(c.canal_origem, '') = 'kyte_historico'),
           (coalesce(c.canal_origem, '') = 'ifood'),
           c.created_at
  limit 1;
  v_id := coalesce(v_principal, v_id);

  if v_id is null then
    if not p_criar then
      return null;
    end if;
    insert into public.clientes (empresa_id, nome, telefone, canal_origem, status)
    values (p_empresa_id, coalesce(v_nome, 'Cliente WhatsApp'), public.whatsapp_telefone_canonico(p_wa_id), 'whatsapp', 'ativo')
    on conflict do nothing
    returning id into v_id;
    if v_id is null then
      select c.id into v_id from public.clientes c
      where c.empresa_id = p_empresa_id and c.telefone = public.whatsapp_telefone_canonico(p_wa_id)
      limit 1;
    end if;
  elsif v_nome is not null then
    update public.clientes set nome = v_nome, updated_at = now()
    where id = v_id and (nome is null or btrim(nome) = '' or nome = 'Cliente WhatsApp');
  end if;
  return v_id;
end;
$function$;

revoke all on function public.whatsapp_cliente_da_loja(uuid, text, text, boolean) from public, anon, authenticated;
grant execute on function public.whatsapp_cliente_da_loja(uuid, text, text, boolean) to service_role;

-- Webhook: agenda do celular não cria cliente (troca só a chamada).
do $$
declare
  v_def text := pg_get_functiondef('public.whatsapp_receber_webhook(text, text)'::regprocedure);
  v_antigo text := 'coalesce(v_item->''contact''->>''full_name'', v_item->''contact''->>''first_name''));';
  v_novo text := 'coalesce(v_item->''contact''->>''full_name'', v_item->''contact''->>''first_name''), false);';
begin
  if position(v_antigo in v_def) = 0 then
    raise exception 'trecho da agenda não encontrado em whatsapp_receber_webhook';
  end if;
  execute replace(v_def, v_antigo, v_novo);
end $$;

-- Conversas e mensagens presas em cadastro Kyte já vinculado: passam pro principal.
-- (sem mexer no updated_at da conversa: não é conversa nova)
alter table public.conversas disable trigger trg_conversas_updated;
update public.conversas cv set cliente_id = k.pessoa_id
from public.clientes k
join public.clientes p on p.id = k.pessoa_id and p.deleted_at is null
where cv.cliente_id = k.id and k.canal_origem = 'kyte_historico';
alter table public.conversas enable trigger trg_conversas_updated;

update public.mensagens m set cliente_id = k.pessoa_id
from public.clientes k
join public.clientes p on p.id = k.pessoa_id and p.deleted_at is null
where m.cliente_id = k.id and k.canal_origem = 'kyte_historico';
