-- Rotinas do pg_cron falhando com "connection failed" (11/12/2026).
-- Causa (log do Postgres): "remaining connection slots are reserved..." — limite de 60
-- conexões (Micro). O pg_cron sem background workers abre 1 conexão por rotina, e nos
-- minutos redondos 37–47 rotinas começavam juntas; com o PostgREST/Realtime ocupando ~32
-- no horário comercial, faltava vaga.
-- Correção: (1) as 8 rotinas da 99Food que rodam a cada minuto viram 1 só (1 conexão);
-- (2) as de 2, 5, 15, 20 e 30 min deixam de começar no mesmo minuto.
-- Para voltar: recriar os 8 jobs com os comandos abaixo e repor os horários originais
-- (*/2, */5, */15, */20, */30).

create or replace function public.cron_food99_minuto()
returns void
language plpgsql
set search_path = public
as $$
declare
  v_passo text;
  v_passos text[] := array[
    'food99_carga_catalogo_passo',
    'food99_conciliar_estoque',
    'food99_processar_conexoes',
    'food99_enviar_estoque_sync',
    'food99_garantir_reabertura',
    'food99_enviar_itens',
    'food99_manter_tokens',
    'food99_verificar_conexao'
  ];
begin
  foreach v_passo in array v_passos loop
    begin
      -- Cada passo isolado: o erro de um não desfaz nem impede os outros.
      if v_passo = 'food99_enviar_estoque_sync' then
        -- No minuto 7 quem roda é o food99-estoque (completo); igual ao job antigo.
        if extract(minute from now())::int <> 7 then
          perform public.food99_enviar_estoque_sync(false);
        end if;
      else
        execute format('select public.%I()', v_passo);
      end if;
    exception when others then
      insert into public.eventos_sistema (tipo_evento, tabela_origem, dados)
      values ('cron_erro', 'cron_food99_minuto',
              jsonb_build_object('passo', v_passo, 'erro', sqlerrm, 'sqlstate', sqlstate));
    end;
  end loop;
end;
$$;

revoke all on function public.cron_food99_minuto() from public, anon, authenticated;

select cron.unschedule(jobname) from cron.job
 where jobname in ('food99-carga-catalogo','food99-conciliar','food99-conexoes','food99-estoque-sync',
                   'food99-garantir-reabertura','food99-itens','food99-manter-token','food99-verificar-conexao');

select cron.schedule('food99-minuto', '* * * * *', 'select public.cron_food99_minuto()');

-- Espalhar os horários.
select cron.alter_job(jobid, schedule := s.novo)
  from cron.job j
  join (values
    -- a cada 2 min: minutos ímpares
    ('atendente-cobrar-loja', '1-59/2 * * * *'),
    ('ifood-conferir-eventos', '1-59/2 * * * *'),
    ('notificar-carrinhos-abandonados', '1-59/2 * * * *'),
    ('social-avisar-status', '1-59/2 * * * *'),
    ('social-publicar', '1-59/2 * * * *'),
    -- a cada 5 min: 2 por deslocamento (pausas e ajustes logo no 1º)
    ('processar-pausas-loja', '1-59/5 * * * *'),
    ('processar-ajustes-temporarios', '1-59/5 * * * *'),
    ('notificar-pedidos-atrasados-entrega', '2-59/5 * * * *'),
    ('notificar-pedidos-hora-saida-entrega', '2-59/5 * * * *'),
    ('ifood-polling-reserva', '3-59/5 * * * *'),
    ('notificar-disputas-proximas-do-prazo', '3-59/5 * * * *'),
    ('clima-processar', '4-59/5 * * * *'),
    ('ia-uso-coletar', '4-59/5 * * * *'),
    -- a cada 15 min
    ('cancelar-pedidos-pagamento-abandonado', '6-59/15 * * * *'),
    ('notificar-pedidos-parados', '8-59/15 * * * *'),
    ('guias-rascunho-instagram', '11-59/15 * * * *'),
    ('inari-conciliar-assinaturas', '13-59/15 * * * *'),
    -- a cada 20 e 30 min
    ('contas-sync-bancos', '9-59/20 * * * *'),
    ('sincronizar-catalogo-marketplace-periodico', '14,44 * * * *')
  ) as s(nome, novo) on s.nome = j.jobname;

-- Comandos antigos (para voltar):
-- food99-carga-catalogo      select public.food99_carga_catalogo_passo()
-- food99-conciliar           select public.food99_conciliar_estoque()
-- food99-conexoes            select public.food99_processar_conexoes()
-- food99-estoque-sync        select case when extract(minute from now())::int = 7 then 0 else public.food99_enviar_estoque_sync(false) end
-- food99-garantir-reabertura select public.food99_garantir_reabertura()
-- food99-itens               select public.food99_enviar_itens()
-- food99-manter-token        select public.food99_manter_tokens()
-- food99-verificar-conexao   select public.food99_verificar_conexao()
