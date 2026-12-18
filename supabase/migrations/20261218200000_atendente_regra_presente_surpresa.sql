-- 18/12 (Lucas): a atendente não sabia o que é o "presente surpresa" do 2º toque de Natal
-- (é o convite do ensaio grátis, que sai depois da entrega). Regra da loja: não revelar nem
-- inventar. TIRAR em 24/12 (pendência no Cérebro).
update whatsapp_plantao
   set atendente_regras = atendente_regras || jsonb_build_object('regras_extras',
     coalesce(atendente_regras->'regras_extras', '[]'::jsonb) || jsonb_build_array(
       'Presente surpresa de Natal (até 23/12): a loja mandou "preparamos um presente surpresa pra vocês, fazendo seu pedido até 23/12 ele é seu". Se o cliente perguntar qual é o presente, NUNCA conte o que é nem invente (não é desconto, cupom, brinde ou produto). Responda que é surpresa 🎁, que é de quem fizer o pedido até 23/12 e que chega pra ele depois que o pedido for entregue. Depois, siga ajudando com o pedido.'))
 where empresa_id = '3bce0e24-2868-49f3-a9dd-eed921ffc8e4'
   and coalesce(atendente_regras->>'regras_extras', '') not ilike '%presente surpresa%';
