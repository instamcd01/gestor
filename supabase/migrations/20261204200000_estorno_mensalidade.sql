-- Estorno da mensalidade da INARI (o que a LOJA pagou pra plataforma).
-- Usado no arrependimento (CDC art. 49: até 7 dias da contratação online) e pra
-- desfazer cobrança de teste. Quem dispara é a plataforma, nunca o dono da loja:
-- o código 'estorno_assinatura' NÃO está na lista de iniciar_conexao (o dono só
-- gera whatsapp/mercadopago/assinatura); só o service role insere esse tipo.

alter table public.conexoes_pendentes drop constraint if exists conexoes_pendentes_tipo_check;
alter table public.conexoes_pendentes add constraint conexoes_pendentes_tipo_check
  check (tipo = any (array['whatsapp', 'mercadopago', 'assinatura', 'estorno_assinatura']));

-- Registra o estorno já feito no Mercado Pago: a cobrança vira 'refunded', a
-- assinatura fica cancelada e o período pago termina (os dias de teste que
-- ainda restam continuam valendo). Idempotente.
create or replace function public.registrar_estorno_assinatura(p_pagamento_id uuid, p_bruto jsonb)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_empresa_id uuid;
begin
  update pagamentos_assinatura
     set status = 'refunded',
         bruto = coalesce(bruto, '{}'::jsonb) || jsonb_build_object('estorno', p_bruto)
   where id = p_pagamento_id
  returning empresa_id into v_empresa_id;
  if v_empresa_id is null then
    raise exception 'Cobrança não encontrada';
  end if;

  update assinaturas
     set status = case when status = 'ativa' then 'cancelada' else status end,
         cancelada_em = coalesce(cancelada_em, now()),
         pago_ate = least(pago_ate, greatest(coalesce(teste_fim, now()), now())),
         atualizado_em = now()
   where empresa_id = v_empresa_id;
end;
$$;

revoke all on function public.registrar_estorno_assinatura(uuid, jsonb) from public, anon, authenticated;
