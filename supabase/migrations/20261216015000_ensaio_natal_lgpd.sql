-- Ensaio de Natal (16/12, LGPD): a foto do tutor (rosto de pessoa) sai do banco assim que o pacote é entregue.
-- A foto do pet fica até o fim da campanha porque a compra paga reaproveita a da grátis (_ensaio_natal_paga_interceptar);
-- em 01/01 00h30 (Brasília) as fotos originais de todos são apagadas do banco. O pet continua no cadastro do cliente.

create or replace function public._ensaio_natal_limpar_tutor()
 returns trigger
 language plpgsql
 set search_path to 'public'
as $function$
begin
  if new.status = 'enviado' and old.status is distinct from 'enviado' then
    new.tutor_b64 := null;
    new.tutor_b64_media := null;
  end if;
  return new;
end $function$;

drop trigger if exists trg_ensaio_natal_limpar_tutor on public.ensaio_natal;
create trigger trg_ensaio_natal_limpar_tutor before update of status on public.ensaio_natal
  for each row execute function public._ensaio_natal_limpar_tutor();

-- o que já foi entregue
update public.ensaio_natal set tutor_b64 = null, tutor_b64_media = null where status = 'enviado' and tutor_b64 is not null;

select cron.unschedule(jobid) from cron.job where jobname = 'ensaio-natal-limpar-fotos';
select cron.schedule('ensaio-natal-limpar-fotos', '30 3 1 1 *',
  $$update public.ensaio_natal set foto_b64 = null, foto_b64_media = null, tutor_b64 = null, tutor_b64_media = null
     where foto_b64 is not null or tutor_b64 is not null$$);
