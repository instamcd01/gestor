-- INARI antes da 2ª loja (02/12/2026): tirar a Delivery Pet fixa do banco.
--
-- 1) Link do site na atendente (preparar / buscar_produto / chamar_dono): a loja sem
--    domínio caía em deliverypetexpress.com.br → agora cai em dominio_base_lojas().
-- 2) Texto do aviso de localização do iFood (campanhas_pendentes_envio_automatico):
--    "Aqui é da Delivery Pet" → nome da loja.
-- 3) Cardápio enviado à 99 (food99_catalogo_corpo[_ids]): id/nome do menu fixos →
--    catalogo_slug e nome da loja. A Delivery Pet real continua 'delivery-pet' / 'Delivery Pet'.
--
-- Já aplicado em produção pelo MCP em 02/12 com troca de texto sobre a definição viva
-- (backup em _backup_funcoes: <nome>_antes_02_12_multiloja). Reaplicar é inofensivo:
-- função que já não tem o trecho fica como está.
do $$
declare r record; v_def text; v_novo text;
  v_menu_old text := $q$'app_menu_id','delivery-pet','menu_name','Delivery Pet'$q$;
  v_menu_new text := $q$'app_menu_id',coalesce((select nullif(catalogo_slug,'') from empresas where id=p_empresa),'loja-'||left(p_empresa::text,8)),'menu_name',(select nome from empresas where id=p_empresa)$q$;
begin
  for r in select p.oid, p.proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace
           where n.nspname='public' and p.proname in ('whatsapp_atendente_buscar_produto','whatsapp_atendente_chamar_dono','whatsapp_atendente_preparar','campanhas_pendentes_envio_automatico','food99_catalogo_corpo','food99_catalogo_corpo_ids')
  loop
    v_def := pg_get_functiondef(r.oid);
    v_novo := replace(v_def, $q$'deliverypetexpress.com.br')$q$, 'dominio_base_lojas())');
    v_novo := replace(v_novo, $q$'Oi! Aqui é da Delivery Pet 🐾 Recebemos$q$, $q$'Oi! Aqui é da ' || e.nome || ' 🐾 Recebemos$q$);
    v_novo := replace(v_novo, v_menu_old, v_menu_new);
    if v_novo <> v_def then execute v_novo; end if;
  end loop;
end $$;

-- 4) Evento do iFood é da loja dona do merchantId, não da credencial que o recebeu.
--    Com 2 lojas no mesmo app de produção, o robô de eventos (n8n) resolve a loja pelo
--    segredo do app e gravaria tudo na 1ª loja. Antes de gravar, o banco corrige pela
--    loja cujo id_loja_plataforma = merchantId do evento (config iFood ativa).
create or replace function public.ifood_evento_empresa_por_merchant()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_merchant text; v_emp uuid;
begin
  begin
    v_merchant := new.payload::jsonb->>'merchantId';
  exception when others then
    return new;
  end;
  if coalesce(v_merchant, '') = '' then return new; end if;

  select c.empresa_id into v_emp
  from empresa_marketplace_config c
  join marketplaces m on m.id = c.marketplace_id and m.nome ilike 'ifood%'
  where c.id_loja_plataforma = v_merchant and c.ativo
  order by c.updated_at desc nulls last
  limit 1;

  if v_emp is not null and v_emp is distinct from new.empresa_id then
    new.empresa_id := v_emp;
  end if;
  return new;
end $$;

drop trigger if exists trg_ifood_evento_empresa_por_merchant on public.ifood_eventos_recebidos;
create trigger trg_ifood_evento_empresa_por_merchant
  before insert on public.ifood_eventos_recebidos
  for each row execute function public.ifood_evento_empresa_por_merchant();
