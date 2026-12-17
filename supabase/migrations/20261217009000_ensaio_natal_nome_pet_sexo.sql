-- 17/12 (cliente da Nala): "Dela. Nala" e depois "É fêmea" → o robô gravou "Fêmea" como nome.
-- Agora: tira "dele/dela" do começo ("Dela. Nala" → "Nala") e recusa sexo/espécie sozinhos como nome
-- (fêmea, macho, menina, menino, cachorro, cadela, gato, gata, dele, dela, ele, ela).
do $do$
declare f text; n text;
begin
  foreach n in array array['_ensaio_natal_interceptar_gratis', '_ensaio_natal_paga_interceptar'] loop
    f := pg_get_functiondef(('public.' || n)::regproc);
    f := replace(f, $a$|se chama|chama)\s+'$a$, $a$|se chama|chama|(é )?(dele|dela)[.,:!]?)\s+'$a$);
    f := replace(f, $a$and lower(v_nome) !~ '^(ensaio$a$,
      $a$and lower(v_nome) !~ '^(f[eê]mea|macho|menin[ao]|cachorr[ao]|cadela|gat[ao]|dele|dela|ele|ela)$' and lower(v_nome) !~ '^(ensaio$a$);
    f := replace(f, $a$and lower(v_txt) !~$a$,
      $a$and lower(v_txt) !~ '^(f[eê]mea|macho|menin[ao]|cachorr[ao]|cadela|gat[ao]|dele|dela|ele|ela)$' and lower(v_txt) !~$a$);
    execute f;
  end loop;
end $do$;
