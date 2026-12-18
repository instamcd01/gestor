-- 18/12 (Lucas): mensagem do 2º toque de Natal (presente surpresa) sem o link do site.
-- Entra logo depois do "Fazendo seu pedido até 23/12, ele é seu".
update campanhas_ativacao
   set mensagem_padrao = replace(mensagem_padrao,
         E'Fazendo seu pedido até *23/12*, ele é seu 😉',
         E'Fazendo seu pedido até *23/12*, ele é seu 😉\n\n👉 https://deliverypetexpress.com.br')
 where origem_sistema = 'natal_presente_surpresa'
   and mensagem_padrao not like '%deliverypetexpress.com.br%';
