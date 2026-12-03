-- INARI (04/12) — mapa, iFood: a loja conecta a sessão do Separador sozinha (antes o código era criado à mão).
-- Tela Robôs do iFood → "Conectar iFood": gera o código de uso único (2 h) e monta o favorito.
-- A função ifood-chat (ação conectar) já confere que o login enxerga o chat DESTA loja.
-- O robô do Portal usa essa mesma sessão do Separador (não precisa de conexão separada).

create or replace function public.ifood_gerar_codigo_conexao()
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  v_emp uuid := get_empresa_id();
  v_cod text;
  v_exp timestamptz := now() + interval '2 hours';
begin
  if v_emp is null or coalesce(get_papel(), '') not in ('dono', 'gerente') then
    raise exception 'Só o dono ou gerente da loja pode conectar o iFood';
  end if;
  if not exists (select 1 from empresa_marketplace_config c
                  where c.empresa_id = v_emp and c.marketplace_id = 'd4811153-e210-47b0-b910-ee0440914f60'::uuid and coalesce(c.id_loja_plataforma, '') <> '') then
    raise exception 'Cadastre primeiro a loja do iFood (Integração iFood) antes de conectar';
  end if;
  -- invalida códigos anteriores ainda não usados desta loja
  update ifood_chat_codigos set expira_em = now() where empresa_id = v_emp and usado_em is null and expira_em > now();
  v_cod := encode(gen_random_bytes(16), 'hex');
  insert into ifood_chat_codigos (codigo, empresa_id, expira_em) values (v_cod, v_emp, v_exp);
  return jsonb_build_object('codigo', v_cod, 'expira_em', v_exp,
                            'pagina', 'https://' || dominio_base_lojas() || '/ifood/conectar');
end $$;
revoke all on function public.ifood_gerar_codigo_conexao() from public, anon;
grant execute on function public.ifood_gerar_codigo_conexao() to authenticated;
