-- iFood no domingo (achados de 08/12):
-- 1) a pré-configuração DOMINGO dependia da agenda do próprio Portal e não valeu
--    em 22/11, 29/11 nem 06/12 → o robô passa a clicar "Usar agora" às 00:05
--    (a volta pra Padrão às 23:26 já existia). Feriado no domingo: vale a FERIADO.
-- 2) a verificação dava "ok" pelo 1º pedido (feito com a loja fechada ou de longe)
--    → olha todos os pedidos feitos com a loja aberta, avisa na hora se um sair
--    com prazo curto e só diz "ok" 1 h depois do fechamento, se o robô também confirmou.

-- 1) agenda: só acrescenta o bloco do domingo na função que está no ar
do $mig$
declare v_def text := pg_get_functiondef('public.ifood_portal_agendar()'::regprocedure);
  v_marca text := '      -- promoções pagas pela loja: sai 00:05';
  v_bloco text := $b$      -- domingo comum: o robô liga a pré-configuração (a agenda do Portal não funcionou)
      if v_dia_dom and not v_dia_fer and coalesce(v_cfg->>'preconfig_domingo', '') <> '' then
        insert into ifood_portal_tarefas (empresa_id, acao, parametros, executar_em, motivo)
        values (e.id, 'usar_preconfig', jsonb_build_object('nome', v_cfg->>'preconfig_domingo', 'esperado_min', 59),
                (d::timestamp + time '00:05') at time zone 'America/Sao_Paulo', 'domingo ' || to_char(d, 'DD/MM'))
        on conflict do nothing;
        if found then n := n + 1; end if;
      end if;

$b$;
begin
  if position('domingo comum: o robô liga' in v_def) > 0 then return; end if;
  if position(v_marca in v_def) = 0 then raise exception 'ifood_portal_agendar mudou: marca não encontrada'; end if;
  execute replace(v_def, v_marca, v_bloco || v_marca);
end $mig$;

-- 2) verificação
alter table public.ifood_config_verificacoes drop constraint ifood_config_verificacoes_status_check;
alter table public.ifood_config_verificacoes add constraint ifood_config_verificacoes_status_check
  check (status in ('aguardando','ok','nao_aplicada','sem_pedidos','inconclusiva'));

-- Pedidos do iFood do dia que servem de prova: entrega, feitos com a loja aberta
-- e sem agendamento (prazo até 2 h acima do mínimo esperado).
create or replace function public._ifood_prazos_do_dia(p_emp uuid, p_data date, p_prazo_min integer)
returns table (n integer, menor integer)
language sql
stable
security definer
set search_path to 'public'
as $function$
  with h as (
    select horario_funcionamento -> (array['domingo','segunda','terca','quarta','quinta','sexta','sabado'])[extract(dow from p_data)::int + 1] dia
    from empresas where id = p_emp
  ), x as (
    select extract(epoch from (mp.entrega_prevista_fim - p.created_at)) / 60 prazo
    from marketplace_pedidos mp join pedidos p on p.id = mp.pedido_id cross join h
    where p.empresa_id = p_emp and p.canal_venda = 'ifood' and p.status <> 'cancelado'
      and p.created_at >= p_data::timestamp at time zone 'America/Sao_Paulo'
      and p.created_at < (p_data + 1)::timestamp at time zone 'America/Sao_Paulo'
      and (p.created_at at time zone 'America/Sao_Paulo')::time >= coalesce((h.dia->>'abre')::time, time '08:00')
      and mp.entrega_prevista_fim is not null and coalesce(p.tipo_entrega_marketplace, 'DELIVERY') = 'DELIVERY'
  )
  select count(*)::int, round(min(prazo))::int from x where prazo <= p_prazo_min + 120
$function$;
revoke all on function public._ifood_prazos_do_dia(uuid, date, integer) from public, anon, authenticated;

create or replace function public.ifood_verificar_config_domingo()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare e record; v_agora timestamp := now() at time zone 'America/Sao_Paulo'; v_hoje date := v_agora::date;
  v record; v_ver record; n int := 0; v_robo_ok boolean; v_status text;
begin
  if extract(dow from v_hoje) <> 0 then return 0; end if;
  for e in select id, ifood_prazo_minimo_domingo p, least(coalesce((horario_funcionamento->'domingo'->>'fecha')::time, time '15:00'), time '19:30') + interval '1 hour' conclui
           from empresas where ativa and deleted_at is null and ifood_prazo_minimo_domingo is not null loop
    insert into ifood_config_verificacoes (empresa_id, data, esperado, prazo_min_esperado)
    values (e.id, v_hoje, 'domingo', e.p) on conflict do nothing;
    select * into v_ver from ifood_config_verificacoes where empresa_id = e.id and data = v_hoje and esperado = 'domingo';
    continue when v_ver.status <> 'aguardando';

    select * into v from _ifood_prazos_do_dia(e.id, v_hoje, e.p::int);

    if v.n > 0 and v.menor < e.p - 5 then
      v_status := 'nao_aplicada';            -- prova de que não entrou: avisa na hora
    elsif v_agora::time < e.conclui then
      update ifood_config_verificacoes set pedidos_vistos = v.n, menor_prazo_visto = v.menor where id = v_ver.id;
      continue;                              -- prazo longo pode ser só distância: espera o dia todo
    elsif v.n = 0 then
      v_status := 'sem_pedidos';
    else
      select exists (select 1 from ifood_portal_tarefas t where t.empresa_id = e.id and t.acao = 'usar_preconfig' and t.status = 'ok'
                       and t.motivo not like 'volta %' and (t.executar_em at time zone 'America/Sao_Paulo')::date = v_hoje) into v_robo_ok;
      v_status := case when v_robo_ok then 'ok' else 'inconclusiva' end;
    end if;

    update ifood_config_verificacoes set pedidos_vistos = v.n, menor_prazo_visto = v.menor, verificado_em = now(), status = v_status
    where id = v_ver.id;

    if v_status in ('ok','nao_aplicada') then
      insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo)
      values (e.id, 'data_especial',
        case when v_status = 'ok' then 'iFood: configuração de domingo funcionou ✅' else 'iFood: configuração de DOMINGO NÃO entrou ⚠️' end,
        case when v_status = 'ok'
          then 'O robô ligou a pré-configuração e os ' || v.n || ' pedido(s) conferidos hoje saíram com o prazo do domingo (menor prazo: ' || v.menor || ' min).'
          else 'Um pedido do iFood de hoje saiu com prazo de ' || v.menor || ' min (o domingo começa em ' || e.p || '). Abra o Portal › Configurações › Entrega › Pré-configurações › DOMINGO › "Usar agora".' end,
        'data_especial');
      n := n + 1;
    end if;
  end loop;
  return n;
end $function$;

-- 8h às 20h30 de Brasília; a função para sozinha quando conclui (1 h depois do fechamento)
select cron.alter_job((select jobid from cron.job where jobname = 'ifood-verificar-config-domingo'), schedule := '0,30 11-23 * * 0');

-- 3) decisão de 01/12: sem as promoções pagas nos domingos 06, 13 e 20/12 (Delivery Pet)
update public.empresas
   set ifood_portal_robo = ifood_portal_robo || jsonb_build_object('sair_promocoes_domingo_ate', '2026-12-20')
 where id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and ifood_portal_robo->>'sair_promocoes_domingo_ate' = '2026-11-29';
