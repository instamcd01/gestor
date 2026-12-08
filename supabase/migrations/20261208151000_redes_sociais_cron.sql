-- Redes sociais: robô de publicação (2 min, só chama se tem post na hora), leitura do
-- perfil (1 h), aviso do status (2 min) e lembrete das 18h (21h UTC).
create or replace function public._social_chamar(p_corpo jsonb)
returns bigint language sql security definer set search_path to 'public', 'vault' as $$
  select net.http_post(
    url := 'https://dwswpwxnzjgoohucngbb.supabase.co/functions/v1/social-publicar',
    body := p_corpo,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-guias-segredo',
      (select decrypted_secret from vault.decrypted_secrets where name = 'guias_rascunho_segredo')),
    timeout_milliseconds := 120000);
$$;
revoke execute on function public._social_chamar(jsonb) from public, anon, authenticated;

select cron.schedule('social-publicar', '*/2 * * * *', $$
  select public._social_chamar('{}'::jsonb)
   where exists (select 1 from public.posts_conteudo
                  where status in ('aprovado', 'publicando') and canal in ('stories', 'feed') and agendado_para <= now());
$$);
select cron.schedule('social-avisar-status', '*/2 * * * *', 'select public.social_avisar_status();');
select cron.schedule('social-sincronizar', '13 * * * *', $$select public._social_chamar('{"sincronizar":true}'::jsonb);$$);
select cron.schedule('social-lembrete', '0 21 * * *', 'select public.social_lembrete_diario();');
