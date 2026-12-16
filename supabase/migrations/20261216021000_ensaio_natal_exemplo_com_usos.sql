-- Ensaio de Natal: a imagem de exemplo da oferta ganha embaixo a faixa "Pra guardar de lembrança ou dar de presente"
-- (porta-retrato, caneca, ímã de geladeira, presente pra vovó). Aprovada pelo Lucas em 16/12. Link assinado por 1 ano.
create or replace function public._ensaio_natal_exemplo_link()
 returns text language sql stable
as $function$ select 'https://dwswpwxnzjgoohucngbb.supabase.co/storage/v1/object/sign/ensaio-natal/exemplo/exemplo-6-cenarios-usos.jpg?token=eyJraWQiOiIyNzk0OWY5NC03YzU1LTQ2NmQtYjg3OS1lYWZkYzJkZjU2OGIiLCJhbGciOiJIUzI1NiJ9.eyJ1cmwiOiJlbnNhaW8tbmF0YWwvZXhlbXBsby9leGVtcGxvLTYtY2VuYXJpb3MtdXNvcy5qcGciLCJzY29wZSI6ImRvd25sb2FkIiwiaWF0IjoxNzk3NDM0MzA5LCJleHAiOjE4Mjg5NzAzMDl9.goM6udP13lpgHsysDao1Chb2WnJ75xQwqYC48by9j-U'::text $function$;
