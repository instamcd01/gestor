-- 15/12: nome do pet — tira "ela se chama" ANTES de contar palavras e não aceita "obrigada", "ok", "sim" etc. como nome.
do $x$
declare d text; n text; velho text; novo text;
begin
  d := pg_get_functiondef('public._ensaio_natal_interceptar'::regproc);
  velho := $v$    if v_m.tipo = 'text' and v_e.pet_nome is null and length(v_txt) between 2 and 25
       and v_txt !~ '\?' and array_length(regexp_split_to_array(trim(v_txt), '\s+'), 1) <= 3 then
      v_nome := initcap(regexp_replace(trim(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo)),
                        '^(o nome (dele|dela) é|nome:?|é|ele se chama|ela se chama)\s+', '', 'i'));$v$;
  novo := $v$    v_nome := trim(regexp_replace(regexp_replace(trim(coalesce(v_m.metadata->'whatsapp'->'text'->>'body', v_m.conteudo, '')),
                 '^(o nome (dele|dela) é|o nome é|nome:?|é|ele se chama|ela se chama|se chama|chama)\s+', '', 'i'), '[!.,🐾❤️😍🥰]+$', ''));
    if v_m.tipo = 'text' and v_e.pet_nome is null and length(v_nome) between 2 and 20 and v_nome !~ '[?0-9]'
       and array_length(regexp_split_to_array(v_nome, '\s+'), 1) <= 3
       and lower(v_nome) !~ '^(obrigad|valeu|ok|oi|ol[aá]|bom dia|boa (tarde|noite)|sim|n[aã]o|t[aá]|blz|beleza|kk|haha|pode|certo|show|top|perfeito|legal|aguard|espera|j[aá])' then
      v_nome := initcap(v_nome);$v$;
  n := replace(d, velho, novo);
  if n = d then
    if position('obrigad|valeu' in d) > 0 then return; end if;
    raise exception 'trecho do nome nao encontrado';
  end if;
  execute n;
end $x$;
