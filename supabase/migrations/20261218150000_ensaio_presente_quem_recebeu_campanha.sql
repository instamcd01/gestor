-- 2º toque de Natal (18/12, campanha natal_presente_surpresa): a mensagem promete um presente
-- surpresa pra quem pedir até 23/12; o presente é o convite do ensaio grátis que o gatilho
-- _ensaio_natal_convidar_pedido manda quando o pedido é entregue. O gatilho exigia
-- aceita_lembrete_whatsapp (205 dos 516 da lista não têm) — o presente prometido não chegaria.
-- Agora quem recebeu essa campanha também ganha o convite.
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public._ensaio_natal_convidar_pedido'::regproc);
  if position('natal_presente_surpresa' in d) > 0 then return; end if;
  n := replace(d, 'if (not v_aceita and not v_mkt) or',
    'if (not v_aceita and not v_mkt and not exists (
        select 1 from campanha_contatos cc join campanhas_ativacao ca on ca.id = cc.campanha_id
        where ca.empresa_id = new.empresa_id and ca.origem_sistema = ''natal_presente_surpresa''
          and cc.enviado_em is not null and right(cc.telefone, 9) = right(v_tel, 9))) or');
  if n = d then raise exception 'trecho não encontrado em _ensaio_natal_convidar_pedido'; end if;
  execute n;
end $$;
