-- INARI: certificado digital por loja (emissor NFC-e e busca de NF-e de entrada).
-- `certificado_segredo` = prefixo dos 2 segredos no Vault: <prefixo>_cert_pem e
-- <prefixo>_key_pem. A Delivery Pet fica com o prefixo que já usava
-- (nfe_certificado → nfe_certificado_cert_pem / nfe_certificado_key_pem):
-- nada muda pra ela.

insert into _backup_funcoes (nome, def, em)
select p.proname, pg_get_functiondef(p.oid), now()
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname in ('fiscal_nfce_payload', 'fiscal_nfce_pegar_cancelamentos');

alter table fiscal_config add column if not exists certificado_segredo text;
comment on column fiscal_config.certificado_segredo is
  'Prefixo do certificado A1 da loja no Vault (<prefixo>_cert_pem / <prefixo>_key_pem). Nulo = loja sem certificado.';

update fiscal_config set certificado_segredo = 'nfe_certificado'
 where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and certificado_segredo is null;

-- Payload da nota passa a levar o certificado da loja (só o nome do segredo).
do $$
declare v_def text;
begin
  v_def := pg_get_functiondef('public.fiscal_nfce_payload(uuid)'::regprocedure);
  if position('certificado_segredo' in v_def) = 0 then
    v_def := replace(v_def, $a$'chave_anterior', v_n.chave,$a$,
                            $a$'chave_anterior', v_n.chave, 'certificado_segredo', v_c.certificado_segredo,$a$);
    if position('certificado_segredo' in v_def) = 0 then
      raise exception 'fiscal_nfce_payload: trecho esperado não encontrado';
    end if;
    execute v_def;
  end if;
end $$;

create or replace function public.fiscal_nfce_pegar_cancelamentos(p_limite integer default 5)
 returns jsonb
 language sql
 security definer
 set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object('nota_id', n.id, 'chave', n.chave, 'protocolo', n.protocolo, 'motivo', n.cancelamento_motivo,
    'ambiente', n.ambiente, 'pedido_numero', null,
    'csc_id', null, 'csc_segredo', null, 'certificado_segredo', c.certificado_segredo,
    'emitente', jsonb_build_object('cnpj', c.cnpj, 'razao_social', c.razao_social, 'uf', c.uf))), '[]'::jsonb)
  from (select * from notas_fiscais where status = 'cancelar' order by updated_at limit p_limite) n
  join fiscal_config c on c.empresa_id = n.empresa_id;
$function$;
