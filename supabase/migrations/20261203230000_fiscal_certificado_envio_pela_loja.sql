-- INARI: a loja envia o próprio certificado A1 (Gestor → função fiscal-certificado
-- → inari-fiscal /certificado, que converte o .pfx e chama fiscal_salvar_certificado).
-- Segurança: CNPJ e certificado da configuração fiscal só mudam pelo sistema
-- (antes a loja podia editar e apontar pro CNPJ/certificado de outra loja e
-- receber as notas de entrada dela). O CNPJ passa a vir do próprio certificado.

alter table fiscal_config
  add column if not exists certificado_validade timestamptz,
  add column if not exists certificado_titular text,
  add column if not exists certificado_enviado_em timestamptz;

create or replace function public.fiscal_config_protege_campos()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  -- service role / migrações (postgres) podem tudo; usuário da loja não mexe em
  -- CNPJ nem no certificado.
  if coalesce(auth.role(), '') = 'service_role' or current_user in ('postgres', 'supabase_admin') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.certificado_segredo is not null or new.cnpj is not null or new.certificado_validade is not null then
      raise exception 'CNPJ e certificado entram pelo envio do certificado digital';
    end if;
  elsif new.cnpj is distinct from old.cnpj
     or new.certificado_segredo is distinct from old.certificado_segredo
     or new.certificado_validade is distinct from old.certificado_validade
     or new.certificado_titular is distinct from old.certificado_titular
     or new.certificado_enviado_em is distinct from old.certificado_enviado_em
     or new.empresa_id is distinct from old.empresa_id then
    raise exception 'CNPJ e certificado só mudam pelo envio do certificado digital';
  end if;
  return new;
end $function$;

drop trigger if exists trg_fiscal_config_protege_campos on fiscal_config;
create trigger trg_fiscal_config_protege_campos
  before insert or update on fiscal_config
  for each row execute function fiscal_config_protege_campos();

-- Chamado só pelo inari-fiscal (service role) depois de abrir o .pfx com a senha.
create or replace function public.fiscal_salvar_certificado(
  p_empresa uuid, p_cert_pem text, p_key_pem text, p_cnpj text, p_validade timestamptz, p_titular text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'vault'
as $function$
declare
  v_cfg fiscal_config;
  v_prefixo text;
  v_cnpj text := regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g');
  v_id uuid;
begin
  if length(v_cnpj) <> 14 then
    raise exception 'certificado sem CNPJ (precisa ser e-CNPJ A1)';
  end if;
  if p_cert_pem !~ '-----BEGIN CERTIFICATE-----' or p_key_pem !~ '-----BEGIN [A-Z ]*PRIVATE KEY-----' then
    raise exception 'certificado ou chave em formato inesperado';
  end if;
  select * into v_cfg from fiscal_config where empresa_id = p_empresa for update;
  if not found then
    raise exception 'loja sem configuração fiscal';
  end if;
  if v_cfg.cnpj is not null and regexp_replace(v_cfg.cnpj, '\D', '', 'g') <> v_cnpj then
    raise exception 'o certificado é do CNPJ %, diferente do CNPJ da loja (%)', v_cnpj, v_cfg.cnpj;
  end if;
  if exists (select 1 from fiscal_config where empresa_id <> p_empresa and regexp_replace(coalesce(cnpj, ''), '\D', '', 'g') = v_cnpj) then
    raise exception 'este CNPJ já está em outra loja da INARI';
  end if;

  -- A DP mantém o prefixo que já usava; loja nova ganha um próprio.
  v_prefixo := coalesce(v_cfg.certificado_segredo, 'nfe_cert_' || replace(p_empresa::text, '-', ''));

  select id into v_id from vault.secrets where name = v_prefixo || '_cert_pem';
  if v_id is null then perform vault.create_secret(p_cert_pem, v_prefixo || '_cert_pem');
  else perform vault.update_secret(v_id, p_cert_pem); end if;
  v_id := null;
  select id into v_id from vault.secrets where name = v_prefixo || '_key_pem';
  if v_id is null then perform vault.create_secret(p_key_pem, v_prefixo || '_key_pem');
  else perform vault.update_secret(v_id, p_key_pem); end if;

  update fiscal_config
     set cnpj = v_cnpj, certificado_segredo = v_prefixo, certificado_validade = p_validade,
         certificado_titular = left(p_titular, 200), certificado_enviado_em = now(), updated_at = now()
   where empresa_id = p_empresa;

  return jsonb_build_object('cnpj', v_cnpj, 'validade', p_validade, 'titular', p_titular);
end $function$;

revoke all on function public.fiscal_salvar_certificado(uuid, text, text, text, timestamptz, text) from public, anon, authenticated;
grant execute on function public.fiscal_salvar_certificado(uuid, text, text, text, timestamptz, text) to service_role;
