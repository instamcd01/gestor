-- Preços de lançamento da INARI (Lucas aprovou a estratégia em 04/12).
-- Vitrine: Loja Online R$ 199 e Completo R$ 349; atendente IA = +R$ 197 (planos
-- "+ Atendente IA", porque a assinatura tem 1 plano só). Essencial sai da
-- vitrine até a loja conseguir começar sozinha (fica ativo, R$ 99, oculto).
-- NFC-e e o resto da base valem em todos os planos (não são módulo).
-- Conteúdo Social não é vendido por enquanto (congelado).

update planos set preco_mensal = 99, publico = false, ordem = 9,
  descricao = 'Para organizar a loja física (fora da vitrine até existir implantação sozinha)'
 where slug = 'essencial';

update planos set preco_mensal = 199, publico = true, ativo = true, ordem = 1,
  descricao = 'Para vender também pela internet',
  modulos = array['loja_online', 'petcash', 'whatsapp', 'marketing', 'dominio_proprio']
 where slug = 'loja_online';

update planos set preco_mensal = 349, publico = true, ativo = true, ordem = 3,
  descricao = 'Balcão, site, iFood e 99Food no mesmo lugar',
  modulos = array['loja_online', 'petcash', 'whatsapp', 'marketing', 'dominio_proprio',
                  'ifood', '99food', 'notas_fiscais', 'compras', 'entregas',
                  'gestao_financeira', 'planejamento', 'contas_conferencia']
 where slug = 'completo';

insert into planos (slug, nome, descricao, preco_mensal, modulos, ordem, publico, ativo) values
  ('loja_online_ia', 'Loja Online + Atendente IA', 'Loja Online com a atendente que vende pelo WhatsApp (gasto da OpenAI pago pela loja)', 396,
   array['loja_online', 'petcash', 'whatsapp', 'marketing', 'dominio_proprio', 'atendente_ia'], 2, true, true),
  ('completo_ia', 'Completo + Atendente IA', 'Tudo integrado com a atendente que vende pelo WhatsApp (gasto da OpenAI pago pela loja)', 546,
   array['loja_online', 'petcash', 'whatsapp', 'marketing', 'dominio_proprio',
         'ifood', '99food', 'notas_fiscais', 'compras', 'entregas',
         'gestao_financeira', 'planejamento', 'contas_conferencia', 'atendente_ia'], 4, true, true)
on conflict (slug) do update set nome = excluded.nome, descricao = excluded.descricao,
  preco_mensal = excluded.preco_mensal, modulos = excluded.modulos, ordem = excluded.ordem,
  publico = excluded.publico, ativo = excluded.ativo;
