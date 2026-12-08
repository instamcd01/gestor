-- Carrossel no feed (pedido do Lucas 08/12): midia_url é a capa, midias_extra são as
-- imagens seguintes, na ordem. Nulo = post comum, nada muda. O Instagram aceita até 10.
alter table public.posts_conteudo add column if not exists midias_extra text[];
alter table public.posts_conteudo add constraint posts_conteudo_carrossel_check
  check (midias_extra is null
         or (canal = 'feed' and midia_tipo = 'imagem' and cardinality(midias_extra) between 1 and 9));
