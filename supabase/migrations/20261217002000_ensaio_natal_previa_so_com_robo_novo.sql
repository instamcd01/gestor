-- Ensaio prévia: só oferece a prévia quando o robô NOVO (que chama ensaio_natal_proximo(true)) foi visto nos últimos
-- 10 min. Com o robô antigo ligado (ou robô parado) o lead sem pedido recebe a lista de preços como antes,
-- em vez de ficar esperando uma prévia que ninguém vai gerar.
create or replace function public._ensaio_natal_previa_ativa()
 returns boolean language sql stable security definer set search_path to 'public'
as $function$ select exists (select 1 from ensaio_natal_vigia where chave = 'robo_previa' and em > now() - interval '10 minutes') $function$;
revoke execute on function public._ensaio_natal_previa_ativa() from public, anon, authenticated;

do $$
declare d text; o text;
begin
  d := pg_get_functiondef('public.ensaio_natal_proximo(boolean)'::regprocedure); o := d;
  d := replace(d, $a$    on conflict (chave) do update set em = excluded.em;
$a$, $a$    on conflict (chave) do update set em = excluded.em;
  if p_previa then
    insert into ensaio_natal_vigia (chave, em) values ('robo_previa', now())
      on conflict (chave) do update set em = excluded.em;
  end if;
$a$);
  if d = o then raise exception 'prévia: trecho não encontrado em ensaio_natal_proximo'; end if;
  execute d;

  d := pg_get_functiondef('public._ensaio_natal_interceptar_gratis(uuid)'::regprocedure); o := d;
  d := replace(d, $a$    if v_pedido is null then
      insert into ensaio_natal$a$, $a$    if v_pedido is null and not _ensaio_natal_previa_ativa() then
      perform _ensaio_natal_enviar_oferta(v_cv.empresa_id, p_conversa, v_tel, null, 0);
      return 'ensaio_natal';
    end if;
    if v_pedido is null then
      insert into ensaio_natal$a$);
  if d = o then raise exception 'prévia: trecho não encontrado em _ensaio_natal_interceptar_gratis'; end if;
  execute d;
end $$;
