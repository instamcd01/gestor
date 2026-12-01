do $$
declare v_emp uuid := '3bce0e24-2868-49f3-a9dd-eed921ffc8e4';
begin
  -- 0) limpa NCM digitado fora do padrão (8 dígitos)
  update produtos set ncm = regexp_replace(ncm, '\D', '', 'g') where empresa_id = v_emp and ncm is not null;
  update produtos set ncm = null where empresa_id = v_emp and ncm is not null and ncm !~ '^\d{8}$';
  update produtos set ncm_fonte = 'produto' where empresa_id = v_emp and ncm is not null and ncm_fonte is null;

  -- 1) nota de compra (XML do fornecedor), a mais recente
  update produtos p set ncm = nf.ncm, ncm_fonte = 'nota_compra'
  from (select distinct on (produto_id) produto_id, regexp_replace(ncm, '\D', '', 'g') ncm
          from itens_entrada where produto_id is not null and regexp_replace(coalesce(ncm,''), '\D', '', 'g') ~ '^\d{8}$'
         order by produto_id, created_at desc) nf
  where nf.produto_id = p.id and p.empresa_id = v_emp and p.ncm is null;

  -- 2) fracionado herda do produto pai; variante herda do pai da família
  update produtos p set ncm = pai.ncm, ncm_fonte = 'fracionado'
  from produtos pai where pai.id = p.fracionado_de_id and p.empresa_id = v_emp and p.ncm is null and pai.ncm is not null;
  update produtos p set ncm = pai.ncm, ncm_fonte = 'mesma_marca'
  from produtos pai where pai.id = p.produto_pai_id and p.empresa_id = v_emp and p.ncm is null and pai.ncm is not null;

  -- 3) mesma marca + mesma categoria (NCM mais comum)
  update produtos p set ncm = m.ncm, ncm_fonte = 'mesma_marca'
  from (select distinct on (marca, categoria) marca, categoria, ncm from (
          select lower(trim(marca)) marca, categoria, ncm, count(*) c from produtos
           where empresa_id = v_emp and deleted_at is null and ncm is not null and coalesce(trim(marca),'') <> ''
           group by 1,2,3) x order by marca, categoria, c desc) m
  where p.empresa_id = v_emp and p.ncm is null and lower(trim(p.marca)) = m.marca and p.categoria is not distinct from m.categoria;

  -- 4) padrão da categoria (contador confere: ncm_fonte = 'categoria')
  update produtos p set ncm_fonte = 'categoria', ncm = case
      when p.categoria in ('Ração para Cães','Ração para Gatos','Sachês para Gatos','Sachês para Cães','Pássaros','Roedores','Peixes') then '23099010'
      when p.categoria in ('Petiscos para Cães','Petiscos para Gatos','Alimento Terapêutico') then '23091000'
      when p.categoria = 'Farmácia' and (p.nome ~* '(suplement|vitamin|ograx|omega|ômega|probi|condro|glicopan|organew|pasta)') then '23099090'
      when p.categoria in ('Farmácia','Vermífugos','Dermatológicos') then '30049099'
      when p.categoria in ('Antipulgas Cães','Antipulgas Gatos') then '30049079'
      when p.categoria = 'Areia Sanitária' and p.nome ~* 'sílica|silica' then '28112230'
      when p.categoria = 'Areia Sanitária' and p.nome ~* '(madeira|pinus|granulad)' then '44013100'
      when p.categoria = 'Areia Sanitária' and p.nome ~* '(mandioca|milho|biodegrad|natural|tofu)' then '11081200'
      when p.categoria = 'Areia Sanitária' then '25081000'
      when p.categoria = 'Beleza e Limpeza' then '33051000'
      when p.categoria = 'Tapetes Higiênicos' then '48189090'
      when p.categoria = 'Camas e Colchonetes' then '94049000'
      when p.categoria in ('Limpeza da Casa','Controle de Pragas') then '38089419'
      when p.categoria = 'Educadores, Repelentes e Atrativos' then '33029019'
      when p.categoria = 'Conveniência' then '17049020'
      else '39269090' end
  where p.empresa_id = v_emp and p.ncm is null and p.deleted_at is null;
end $$;
