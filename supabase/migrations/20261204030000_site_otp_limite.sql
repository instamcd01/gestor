-- INARI (04/12) — passo 5 do mapa. Limite de envio do código de login por WhatsApp (robô vvSbhI6JWIqxUvhp),
-- no lugar de captcha (o captcha do Supabase vale pra todos os logins e quebraria o app Gestor e o Kitsune).
-- Uso real (60 dias): no máximo 5 códigos por telefone/hora e 7 no total/hora. Limites com folga: 8 e 40.
-- Bloqueio: o site recebe erro 429 ("muitas tentativas"); bloqueio geral avisa o admin.

alter table public.whatsapp_otp_log enable row level security;
revoke all on public.whatsapp_otp_log from anon, authenticated;
create index if not exists whatsapp_otp_log_tel_quando on public.whatsapp_otp_log (telefone, created_at);
create index if not exists whatsapp_otp_log_quando on public.whatsapp_otp_log (created_at);

insert into public.plataforma_parametros (nome, valor, descricao) values
  ('otp_limite_telefone_hora', '8', 'Máximo de códigos de login por WhatsApp pro mesmo telefone em 1 hora'),
  ('otp_limite_global_hora', '40', 'Máximo de códigos de login por WhatsApp no total em 1 hora (acima disso, bloqueia e avisa o admin)')
on conflict (nome) do nothing;

-- null = pode enviar; 'telefone' / 'global' = bloqueado.
create or replace function public.site_otp_pode_enviar(p_telefone text)
returns text language plpgsql stable security definer set search_path to 'public' as $$
declare
  v_lim_tel int := coalesce((select nullif(valor, '')::int from plataforma_parametros where nome = 'otp_limite_telefone_hora'), 8);
  v_lim_glob int := coalesce((select nullif(valor, '')::int from plataforma_parametros where nome = 'otp_limite_global_hora'), 40);
begin
  if (select count(*) from whatsapp_otp_log where telefone = p_telefone and created_at > now() - interval '1 hour') >= v_lim_tel then
    return 'telefone';
  end if;
  if (select count(*) from whatsapp_otp_log where created_at > now() - interval '1 hour') >= v_lim_glob then
    return 'global';
  end if;
  return null;
end $$;
revoke all on function public.site_otp_pode_enviar(text) from public, anon, authenticated;

-- Código guardado em texto só serve pra investigar envio: apaga o código depois de 1 dia (mantém a linha).
create or replace function public.whatsapp_otp_log_limpar()
returns void language sql security definer set search_path to 'public' as $$
  update whatsapp_otp_log set codigo = '******' where created_at < now() - interval '1 day' and codigo <> '******';
$$;
revoke all on function public.whatsapp_otp_log_limpar() from public, anon, authenticated;
select public.whatsapp_otp_log_limpar();
select cron.schedule('whatsapp-otp-log-limpar', '17 4 * * *', 'select public.whatsapp_otp_log_limpar()');
