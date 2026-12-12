-- 12/12 (Lucas): clientes mandam a mensagem quebrada em vários envios e a atendente responde no meio
-- (ou pergunta de novo o que já foi dito). O WhatsApp não avisa "digitando" pra empresa, então a espera
-- fica esperta: depois dos 8 s fixos do n8n, esta função diz quantos segundos A MAIS esperar.
-- Medição 25/11–12/12 (mensagens seguidas do cliente, sem resposta no meio): 48% chegam em até 8 s,
-- 73% em até 15 s, 85% em até 25 s. Se outra mensagem chegar durante a espera, o preparar descarta esta
-- execução (tem_mensagem_mais_nova) e quem responde é a da última mensagem, que também espera.
create or replace function public.whatsapp_atendente_espera_extra(p_mensagem_id uuid)
returns int language plpgsql stable security definer set search_path to 'public' as $$
declare
  v_m record;
  v_txt text;
  v_seg int := 0;
  v_rajada int;
begin
  select * into v_m from mensagens where id = p_mensagem_id;
  if not found or v_m.direcao <> 'incoming' then return 0; end if;
  -- foto/áudio/localização/botão: já tem tratamento próprio
  if v_m.tipo not in ('text') then return 0; end if;
  v_txt := lower(trim(coalesce(v_m.conteudo, '')));

  -- quantas mensagens o cliente mandou nos últimos 40 s sem resposta nossa no meio (está mandando em pedaços)
  select count(*) into v_rajada from mensagens m
   where m.conversa_id = v_m.conversa_id and m.direcao = 'incoming' and m.created_at > v_m.created_at - interval '40 seconds'
     and m.created_at <= v_m.created_at
     and not exists (select 1 from mensagens o where o.conversa_id = m.conversa_id and o.direcao = 'outgoing'
                       and o.created_at > m.created_at and o.created_at < v_m.created_at);

  if v_txt ~ '^((oi+|ol[aá]|opa|bom dia|boa tarde|boa noite|tudo bem|tudo bom|td bem|e a[ií]|boa|moço|moça)[\s!.,?]*)+$' then
    v_seg := 12;                                   -- só cumprimento: quase sempre vem a pergunta logo depois
  elsif v_txt ~ '(,|:|\.\.\.|\m(e|mas|que|pra|para|com|do|da|de|no|na|o|a|um|uma))$' then
    v_seg := 15;                                   -- frase cortada no meio
  elsif length(v_txt) <= 25 and v_txt !~ '\?' then
    v_seg := 8;                                    -- pedaço curto sem pergunta ("cachorro", "porte pequeno", "rua x 12")
  end if;

  if v_rajada >= 2 then v_seg := greatest(v_seg, 10); end if;   -- já veio em pedaços: espera mais um pouco
  -- resposta curta a uma pergunta nossa ("sim", "pix", "3kg") é resposta completa: não segura
  if v_seg = 8 and v_rajada < 2 and coalesce((
       select o.conteudo ~ '\?[^?]{0,6}$' from mensagens o
        where o.conversa_id = v_m.conversa_id and o.direcao = 'outgoing'
          and o.created_at < v_m.created_at and o.created_at > v_m.created_at - interval '10 minutes'
        order by o.created_at desc limit 1), false) then
    v_seg := 3;
  end if;
  return least(v_seg, 17);                          -- 8 s do n8n + 17 = até 25 s no total
end $$;
revoke all on function public.whatsapp_atendente_espera_extra(uuid) from public, anon, authenticated;

-- 12/12 (Lucas: "pode esperar 60 segundos"): substitui a versão acima. 8 s do n8n + 52 = 60 s sem mensagem nova;
-- resposta curta a uma pergunta nossa ("sim", "pix", "3kg"), sem outras mensagens nos últimos 40 s = 8 + 12 = 20 s.
create or replace function public.whatsapp_atendente_espera_extra(p_mensagem_id uuid)
returns int language plpgsql stable security definer set search_path to 'public' as $$
declare v_m record; v_txt text; v_resp_curta boolean;
begin
  select * into v_m from mensagens where id = p_mensagem_id;
  if not found or v_m.direcao <> 'incoming' then return 0; end if;
  if v_m.tipo not in ('text') then return 0; end if;
  v_txt := lower(trim(coalesce(v_m.conteudo, '')));
  v_resp_curta := length(v_txt) <= 25
    and v_txt !~ '^((oi+|ol[aá]|opa|bom dia|boa tarde|boa noite|tudo bem|tudo bom|td bem|e a[ií]|boa|moço|moça)[\s!.,?]*)+$'
    and v_txt !~ '(,|:|\.\.\.|\m(e|mas|que|pra|para|com|do|da|de|no|na|o|a|um|uma))$'
    and coalesce((select o.conteudo ~ '\?[^?]{0,6}$' from mensagens o
                   where o.conversa_id = v_m.conversa_id and o.direcao = 'outgoing'
                     and o.created_at < v_m.created_at and o.created_at > v_m.created_at - interval '10 minutes'
                   order by o.created_at desc limit 1), false)
    and not exists (select 1 from mensagens m where m.conversa_id = v_m.conversa_id and m.direcao = 'incoming'
                      and m.id <> v_m.id and m.created_at > v_m.created_at - interval '40 seconds' and m.created_at <= v_m.created_at);
  return case when v_resp_curta then 12 else 52 end;
end $$;
revoke all on function public.whatsapp_atendente_espera_extra(uuid) from public, anon, authenticated;
