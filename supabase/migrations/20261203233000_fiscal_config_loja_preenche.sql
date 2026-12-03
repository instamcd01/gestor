-- INARI: a loja preenche a própria configuração fiscal pelo Gestor.
-- * UF, município (com código IBGE) e regime (CRT) passam a ser editáveis pela loja.
-- * CSC (código da Sefaz pro QR da NFC-e) entra pela RPC fiscal_salvar_csc, que
--   guarda o código no Vault; o nome do segredo não pode ser apontado pela loja
--   (senão poderia usar o CSC de outra loja).

grant update (uf, municipio, cod_municipio, crt) on fiscal_config to authenticated;

create or replace function public.fiscal_config_protege_campos()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  if coalesce(auth.role(), '') = 'service_role' or current_user in ('postgres', 'supabase_admin') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.certificado_segredo is not null or new.cnpj is not null or new.certificado_validade is not null
       or new.csc_segredo_homolog is not null or new.csc_segredo_producao is not null then
      raise exception 'CNPJ, certificado e CSC entram pelos botões próprios';
    end if;
  elsif new.cnpj is distinct from old.cnpj
     or new.certificado_segredo is distinct from old.certificado_segredo
     or new.certificado_validade is distinct from old.certificado_validade
     or new.certificado_titular is distinct from old.certificado_titular
     or new.certificado_enviado_em is distinct from old.certificado_enviado_em
     or new.csc_segredo_homolog is distinct from old.csc_segredo_homolog
     or new.csc_segredo_producao is distinct from old.csc_segredo_producao
     or new.empresa_id is distinct from old.empresa_id then
    raise exception 'CNPJ, certificado e CSC só mudam pelos botões próprios';
  end if;
  return new;
end $function$;

create or replace function public.fiscal_salvar_csc(p_ambiente smallint, p_id text, p_csc text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'vault'
as $function$
declare
  v_empresa uuid := get_empresa_id();
  v_cfg fiscal_config;
  v_nome text;
  v_id uuid;
begin
  if v_empresa is null then raise exception 'não autorizado'; end if;
  if p_ambiente not in (1, 2) then raise exception 'ambiente inválido'; end if;
  if coalesce(trim(p_id), '') !~ '^\d{1,6}$' then raise exception 'o ID do CSC tem só números (ex.: 1)'; end if;
  if length(trim(coalesce(p_csc, ''))) < 16 or length(trim(p_csc)) > 36 then raise exception 'o CSC tem de 16 a 36 caracteres'; end if;
  select * into v_cfg from fiscal_config where empresa_id = v_empresa for update;
  if not found then raise exception 'loja sem configuração fiscal'; end if;

  -- A DP mantém o nome que já usava; loja nova ganha um próprio.
  v_nome := case when p_ambiente = 1 then v_cfg.csc_segredo_producao else v_cfg.csc_segredo_homolog end;
  v_nome := coalesce(v_nome, 'fiscal_csc_' || replace(v_empresa::text, '-', '') || case when p_ambiente = 1 then '_producao' else '_homolog' end);

  select id into v_id from vault.secrets where name = v_nome;
  if v_id is null then perform vault.create_secret(trim(p_csc), v_nome);
  else perform vault.update_secret(v_id, trim(p_csc)); end if;

  if p_ambiente = 1 then
    update fiscal_config set csc_id_producao = trim(p_id), csc_segredo_producao = v_nome, updated_at = now() where empresa_id = v_empresa;
  else
    update fiscal_config set csc_id_homolog = trim(p_id), csc_segredo_homolog = v_nome, updated_at = now() where empresa_id = v_empresa;
  end if;
end $function$;

revoke all on function public.fiscal_salvar_csc(smallint, text, text) from public, anon;
grant execute on function public.fiscal_salvar_csc(smallint, text, text) to authenticated;
