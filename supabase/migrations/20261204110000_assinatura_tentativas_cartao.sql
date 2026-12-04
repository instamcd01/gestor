-- Assinatura da INARI só com cartão (formulário do Mercado Pago na página /assinar):
-- cartão recusado não pode queimar o link de uso único (a loja teria que voltar ao app),
-- mas o link também não pode virar teste ilimitado de cartão roubado.
-- tentar_conexao: confere o código SEM consumir e conta a tentativa (máx. p_max).
-- O consumo continua em consumir_conexao, só depois que o Mercado Pago aceitou.
alter table public.conexoes_pendentes add column if not exists tentativas int not null default 0;

create or replace function public.tentar_conexao(p_token text, p_tipo text, p_max int default 5)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_empresa_id uuid;
begin
  update public.conexoes_pendentes
     set tentativas = tentativas + 1
   where token = p_token and tipo = p_tipo and usado_em is null and expira_em > now()
     and tentativas < p_max
  returning empresa_id into v_empresa_id;
  return v_empresa_id;
end;
$$;

revoke all on function public.tentar_conexao(text, text, int) from public, anon, authenticated;
grant execute on function public.tentar_conexao(text, text, int) to service_role;
