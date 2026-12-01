do $$
declare d text; alvo text := $a$  where conversa_id = v_cv.id and direcao = 'outgoing';
$a$;
begin
  d := pg_get_functiondef('public.whatsapp_atendente_preparar'::regproc);
  if position(alvo in d) = 0 then raise exception 'ponto de inserção não encontrado'; end if;
  d := replace(d, alvo, alvo || $b$
  -- 01/12 (auditoria): reação, mídia repetida, "obrigado" pós-despedida, robô de outra empresa e loop não chamam a IA.
  declare v_guarda text := public._whatsapp_atendente_guarda(v_cv.id, v_ultima_saida);
  begin
    if v_guarda is not null then return jsonb_build_object('seguir', false, 'motivo', v_guarda); end if;
  end;
$b$);
  execute d;
end $$;
