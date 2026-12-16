-- Foto e nome mandados em sequência: o atendente (n8n) só processa a última mensagem
-- ("tem_mensagem_mais_nova" descarta a da foto). O interceptar agora, quando a última não é foto,
-- pega a foto mais recente desde que o ensaio pediu a foto. Aplicado via apply_migration
-- (replace no texto da função _ensaio_natal_interceptar, antes do bloco aguardando_foto/aguardando_nome).
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public._ensaio_natal_interceptar'::regproc);
  if position('foto e nome mandados em sequência' in d) > 0 then return; end if;
  n := replace(d,
$a$  if v_e.status in ('aguardando_foto', 'aguardando_nome') then
$a$,
$b$  -- foto e nome mandados em sequência: o atendente só processa a última mensagem;
  -- então, se a última não é foto, pega a foto mais recente desde que o ensaio pediu a foto.
  if v_e.status = 'aguardando_foto' and v_m.tipo <> 'image' then
    declare v_img mensagens%rowtype;
    begin
      select * into v_img from mensagens
       where conversa_id = p_conversa and direcao = 'incoming' and tipo = 'image'
         and created_at >= v_e.updated_at - interval '5 seconds'
       order by created_at desc limit 1;
      if found then
        update ensaio_natal set foto_media_id = v_img.metadata->'whatsapp'->'image'->>'id', foto_mensagem_id = v_img.id,
          foto_em = now(), conversa_id = p_conversa, status = 'aguardando_nome', updated_at = now()
         where id = v_e.id;
        v_e.foto_media_id := v_img.metadata->'whatsapp'->'image'->>'id';
        v_e.status := 'aguardando_nome';
      end if;
    end;
  end if;

  if v_e.status in ('aguardando_foto', 'aguardando_nome') then
$b$);
  if n = d then raise exception 'trecho não encontrado'; end if;
  execute n;
end $$;
