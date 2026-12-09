-- Demanda irregular (Croston/SBA) não caía com produto PARADO (09/12, aprovado pelo Lucas).
-- Croston só atualiza quando há venda: semanas seguidas sem venda no FIM da série
-- não mexem na previsão. Ex.: Golden Fórmula M/G 3kg vendeu 1 a cada ~10 dias em
-- set/out e nada há 44 dias → seguia 0,094/dia → sugeria 3 com 2 em estoque.
-- Correção (decaimento estilo TSB, só no silêncio final): se o produto está parado
-- há mais semanas que o intervalo médio entre vendas, a previsão vira no máximo
-- (tamanho médio da venda ÷ semanas paradas) — cai a cada semana sem venda e volta
-- ao normal na próxima venda. Semana em falta de estoque já sai da série antes
-- (_demanda_produtos), então falta de estoque não conta como "parado".
-- 2ª correção (mesmo dia): INICIALIZAÇÃO. Antes a 1ª venda definia z = tamanho dela
-- e p = semanas até ela (quase sempre 1, porque a série começa quando o produto chega
-- e a 1ª semana vende) → com alpha 0,2 e série curta, "vende toda semana" dominava.
-- Ex.: Dreamies Carne [3,0,0,1,0,0] previa 1,3/semana (real ~0,67). Agora começa
-- pela média da própria série (z0 = média das vendas, p0 = semanas ÷ semanas com venda),
-- a inicialização padrão da literatura.

CREATE OR REPLACE FUNCTION public._croston_forecast_semanal(p_serie numeric[], p_alpha numeric DEFAULT 0.2)
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
DECLARE
  q numeric;
  z_hat numeric;
  p_hat numeric;
  intervalo int := 0;
  previsao numeric;
  n_com_venda int;
BEGIN
  -- p_serie vem da semana mais ANTIGA pra mais RECENTE (ordem cronológica).
  SELECT count(*) FILTER (WHERE x > 0), avg(x) FILTER (WHERE x > 0)
    INTO n_com_venda, z_hat FROM unnest(p_serie) x;
  IF COALESCE(n_com_venda, 0) = 0 THEN
    RETURN 0;
  END IF;
  p_hat := cardinality(p_serie)::numeric / n_com_venda;
  FOREACH q IN ARRAY p_serie LOOP
    intervalo := intervalo + 1;
    IF q > 0 THEN
      z_hat := p_alpha * q + (1 - p_alpha) * z_hat;
      p_hat := p_alpha * intervalo + (1 - p_alpha) * p_hat;
      intervalo := 0;
    END IF;
  END LOOP;
  IF z_hat IS NULL OR p_hat IS NULL OR p_hat = 0 THEN
    RETURN 0;
  END IF;
  -- Correção de viés de Syntetos-Boylan (SBA) — Croston puro superestima
  -- sistematicamente, essa correção é o ajuste padrão da literatura.
  previsao := (1 - p_alpha / 2) * z_hat / p_hat;
  -- Aqui `intervalo` = semanas desde a última venda. Parado além do normal → decai.
  IF intervalo > p_hat THEN
    previsao := LEAST(previsao, z_hat / intervalo);
  END IF;
  RETURN previsao;
END;
$function$;
