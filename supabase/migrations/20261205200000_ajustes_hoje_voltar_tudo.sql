-- Botão "Voltar tudo ao normal" do cartão Hoje: desliga os 6 interruptores de uma vez.
create or replace function public.ajustes_hoje_voltar_tudo()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare v_emp uuid := public.get_empresa_id(); k text; v_res jsonb := '[]';
begin
  if v_emp is null then raise exception 'Sem loja'; end if;
  if public.get_papel() not in ('dono','gerente') then raise exception 'Só dono ou gerente pode mudar as configurações da loja'; end if;
  foreach k in array array['prazo','taxa','frete_gratis','ifood_preconfig','ifood_minimo','ifood_promocoes'] loop
    begin
      perform public.ajuste_hoje_definir(k, false);
      v_res := v_res || jsonb_build_object('chave', k, 'ok', true);
    exception when others then
      v_res := v_res || jsonb_build_object('chave', k, 'ok', false, 'erro', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('ok', true, 'itens', v_res);
end $function$;

revoke all on function public.ajustes_hoje_voltar_tudo() from public, anon;
grant execute on function public.ajustes_hoje_voltar_tudo() to authenticated;
