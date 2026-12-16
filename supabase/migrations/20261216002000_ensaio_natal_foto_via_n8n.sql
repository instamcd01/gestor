-- O token do WhatsApp fica só no n8n (empresa_whatsapp.access_token vazio). Então o n8n
-- (workflow "Ensaio de Natal - fotos e envios", a cada 15 s) baixa a foto do pet e guarda aqui,
-- e envia as mensagens da fila do ensaio. O robô do PC só gera a imagem.
alter table public.ensaio_natal add column if not exists foto_b64 text, add column if not exists foto_b64_media text;

-- fotos que o n8n precisa baixar (foto nova ou trocada)
create or replace function public.ensaio_natal_fotos_baixar()
returns table (id uuid, foto_media_id text) language sql security definer set search_path = public as $$
  select e.id, e.foto_media_id from ensaio_natal e
   where e.foto_media_id is not null and e.foto_b64_media is distinct from e.foto_media_id
     and e.status in ('aguardando_nome', 'na_fila') and e.updated_at > now() - interval '2 days'
   order by e.updated_at limit 5;
$$;

create or replace function public.ensaio_natal_foto_salvar(p_id uuid, p_media text, p_b64 text)
returns void language sql security definer set search_path = public as $$
  update ensaio_natal set foto_b64 = p_b64, foto_b64_media = p_media where id = p_id;
$$;

-- o robô só pega quem já tem a foto baixada; devolve a foto em base64
create or replace function public.ensaio_natal_proximo()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v ensaio_natal%rowtype;
begin
  update ensaio_natal set status = 'na_fila', updated_at = now()
   where status = 'gerando' and updated_at < now() - interval '15 minutes' and tentativas < 3;
  select * into v from ensaio_natal where status = 'na_fila' and tipo = 'gratis'
     and foto_b64 is not null and foto_b64_media = foto_media_id
   order by updated_at limit 1 for update skip locked;
  if not found then return null; end if;
  update ensaio_natal set status = 'gerando', tentativas = tentativas + 1, updated_at = now() where id = v.id;
  return jsonb_build_object('id', v.id, 'empresa_id', v.empresa_id, 'conversa_id', v.conversa_id, 'telefone', v.telefone,
    'pet_nome', v.pet_nome, 'foto_b64', v.foto_b64);
end $$;

revoke all on function public.ensaio_natal_fotos_baixar() from public, anon, authenticated;
revoke all on function public.ensaio_natal_foto_salvar(uuid, text, text) from public, anon, authenticated;
grant execute on function public.ensaio_natal_fotos_baixar() to service_role;
grant execute on function public.ensaio_natal_foto_salvar(uuid, text, text) to service_role;
