-- 01/12 — aplicado via MCP: fiscal_nfce_payload passa 'destinatario' (nome, CPF se válido, endereço do cadastro do cliente,
-- município/UF do emitente) quando a venda é entrega (indPres 4). Sefaz-RJ rejeitava sem (787/788).
-- Também: empresas.imposto_venda_percentual = 7.30 (contador) a partir de 2026-12-01 (dado, não esquema).
select 1;
