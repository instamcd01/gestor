-- 17/12: a trava de revisão (20261217004000/005000) grava status 'revisar', mas o check não tinha esse valor.
alter table public.ensaio_natal drop constraint ensaio_natal_status_check, add constraint ensaio_natal_status_check check (status = any (array[
  'convidado','aguardando_foto','aguardando_nome','na_fila','gerando','enviado','erro','recusado','aguardando_pix',
  'aguardando_pagamento','aguardando_tutor','escolhendo_pet','revisar']));
