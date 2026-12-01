-- 01/12 — aplicado via MCP (migração fiscal_envio_contador) + grants de coluna.
-- fiscal_config: contador_email (edmo.vicente@acessocontabilrj.com.br), contador_envio_auto; razão social → Delivery Systems Comercio e Tecnologia Ltda.
-- Loja pode editar só: ativo, emitir_automatico, ambiente, dados do emitente, contador_*, updated_at (grant por coluna + policy de update).
-- fiscal_envios_contador (fila), fiscal_contador_solicitar (botão/cron), fiscal_contador_mensal (cron 'fiscal-contador-mensal' 0 11 1-5 * *),
-- fiscal_contador_pegar / fiscal_contador_resultado (emissor inari-fiscal /contador/enviar, SMTP),
-- fiscal_nfce_disparar também chama /contador/enviar quando há envio pendente.
-- Definições atuais: pg_get_functiondef no banco.
select 1;
