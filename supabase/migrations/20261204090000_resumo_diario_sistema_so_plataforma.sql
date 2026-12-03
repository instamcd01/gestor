-- Resumo das 8h: a parte "Sistema" (check-up da plataforma) só pra loja com recebe_alertas_sistema
-- (a plataforma/DP). Antes toda loja cliente via "Rotinas do banco falhando..." (INARI, 04/12).
-- Conferido: saída da DP idêntica antes x depois (md5 das duas funções); backup em _backup_funcoes.
do $$
declare d text; f text;
begin
  foreach f in array array['resumo_diario_dono','resumo_diario_dono_v2'] loop
    d := pg_get_functiondef(('public.'||f)::regproc);
    insert into public._backup_funcoes (nome, def, em) values (f || '_antes_sistema_so_plataforma', d, now());
    if f = 'resumo_diario_dono' then
      d := replace(d,
        'if not exists (select 1 from checkup_sistema',
        'if not coalesce((select e.recebe_alertas_sistema from public.empresas e where e.id = p_empresa_id), false) then
    null; -- loja cliente: sem aviso do sistema da plataforma (04/12)
  elsif not exists (select 1 from checkup_sistema');
    else
      d := replace(d,
        'if not exists (select 1 from checkup_sistema',
        'if not coalesce((select e.recebe_alertas_sistema from public.empresas e where e.id = p_empresa_id), false) then
    v_sistema := ''sem avisos''; -- loja cliente: sem aviso do sistema da plataforma (04/12)
  elsif not exists (select 1 from checkup_sistema');
    end if;
    execute d;
  end loop;
end $$;
