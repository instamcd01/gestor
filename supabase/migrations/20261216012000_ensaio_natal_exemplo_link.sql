-- Foto de exemplo (3 cenários que estão à venda) mostrada antes da lista da oferta. Link assinado de 1 ano.
-- Versão com 6 cenários já está no Storage (exemplo/exemplo-6-cenarios.jpg): trocar quando o pacote completo entrar.
create or replace function public._ensaio_natal_exemplo_link()
returns text language sql stable as $f$ select 'https://dwswpwxnzjgoohucngbb.supabase.co/storage/v1/object/sign/ensaio-natal/exemplo/exemplo-3-cenarios.jpg?token=eyJraWQiOiIyNzk0OWY5NC03YzU1LTQ2NmQtYjg3OS1lYWZkYzJkZjU2OGIiLCJhbGciOiJIUzI1NiJ9.eyJ1cmwiOiJlbnNhaW8tbmF0YWwvZXhlbXBsby9leGVtcGxvLTMtY2VuYXJpb3MuanBnIiwic2NvcGUiOiJkb3dubG9hZCIsImlhdCI6MTc5NzQyNjcwNCwiZXhwIjoxODI4OTYyNzA0fQ.uwt1T_mUJWKQT8zVcksNj1OPyjiXIuejQWMSW481_Io'::text $f$;
