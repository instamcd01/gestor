-- Reserva do aviso do Mercado Pago (em 04/12 o MP aprovou a 1ª cobrança da INARI e não avisou):
-- a cada 15 min o site relê no MP as cobranças das assinaturas e registra (idempotente).
select cron.unschedule('inari-conciliar-assinaturas') where exists (select 1 from cron.job where jobname = 'inari-conciliar-assinaturas');
select cron.schedule(
  'inari-conciliar-assinaturas',
  '*/15 * * * *',
  $$select net.http_post(url := 'https://inari.lukz.com.br/api/inari/assinatura/conciliar', body := '{}'::jsonb, timeout_milliseconds := 60000)$$
);
