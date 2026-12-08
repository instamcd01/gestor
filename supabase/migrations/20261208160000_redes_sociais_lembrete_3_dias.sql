-- Lembrete das 18h (pedido do Lucas 08/12): avisar sempre que faltar post, com tempo de
-- criar o lote. Antes só olhava amanhã; agora olha os próximos 3 dias e diz quais faltam.
-- Só conta como garantido o que está aprovado. Um aviso por dia, no máximo.
create or replace function public.social_lembrete_diario()
returns integer
language plpgsql security definer set search_path to 'public' as $$
declare
  c record; n integer := 0;
  v_amanha date := (now() at time zone 'America/Sao_Paulo')::date + 1;
  v_vazios text; v_pendentes text; v_amanha_vazio boolean; v_amanha_pendente boolean;
begin
  for c in select empresa_id from social_config
            where lembrete_ativo and modulo_ativo(empresa_id, 'conteudo_social') loop
    select string_agg(to_char(x.dia, 'DD/MM'), ', ' order by x.dia) filter (where not x.aprovado and not x.pendente),
           string_agg(to_char(x.dia, 'DD/MM'), ', ' order by x.dia) filter (where not x.aprovado and x.pendente),
           bool_or(x.dia = v_amanha and not x.aprovado and not x.pendente),
           bool_or(x.dia = v_amanha and not x.aprovado and x.pendente)
      into v_vazios, v_pendentes, v_amanha_vazio, v_amanha_pendente
      from (select d::date as dia,
                   coalesce(bool_or(p.status = 'aprovado'), false) as aprovado,
                   coalesce(bool_or(p.status = 'pendente_aprovacao'), false) as pendente
              from generate_series(v_amanha, v_amanha + 2, interval '1 day') d
              left join posts_conteudo p
                on p.empresa_id = c.empresa_id and p.canal in ('stories', 'feed')
               and (p.agendado_para at time zone 'America/Sao_Paulo')::date = d::date
             group by 1) x;
    continue when v_vazios is null and v_pendentes is null;

    insert into notificacoes (empresa_id, tipo, titulo, mensagem, entidade_tipo)
    values (c.empresa_id, 'social_lembrete',
            case when v_amanha_vazio then 'Amanhã está sem post'
                 when v_amanha_pendente then 'Falta aprovar o post de amanhã'
                 when v_vazios is not null then 'Os posts estão acabando'
                 else 'Tem post esperando o seu ok' end,
            concat_ws(' ', 'Sem post: ' || v_vazios || '.', 'Esperando o seu ok: ' || v_pendentes || '.',
                      'Abra Redes Sociais para resolver.'),
            'posts_conteudo');
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public.social_lembrete_diario() from public, anon, authenticated;
grant execute on function public.social_lembrete_diario() to service_role;
