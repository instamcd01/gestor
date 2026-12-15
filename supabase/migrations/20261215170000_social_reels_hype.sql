-- Agenda de Redes Sociais: mostrar também os Reels agendados no servidor de vídeos (motor da Hype), só pra consulta.
-- O motor da Hype publica esses Reels; o Gestor só lê a agenda dele pela Edge Function social-reels-agenda
-- (o segredo do motor fica nos segredos da função, nunca no app). Coluna sem permissão de edição pelo app.
alter table public.social_config add column if not exists hype_cliente text;
comment on column public.social_config.hype_cliente is
  'Cliente da loja no motor da Hype (ex.: delivery-pet). Preenchido = a agenda mostra os Reels de lá.';

update public.social_config set hype_cliente = 'delivery-pet'
where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4' and hype_cliente is null;
