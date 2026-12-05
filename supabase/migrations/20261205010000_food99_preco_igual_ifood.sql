-- 99Food usa o MESMO preço do iFood (pedido do Lucas, 04/12, depois do 1º pedido real).
-- Antes: produto_canal da 99 nascia com produtos.preco (preço da loja/site) e ficava parado;
-- 720 de 773 itens estavam com preço de site, 576 mais baratos que no iFood.
-- Configurável por loja: empresa_marketplace_config.preco_igual_ifood (linha da 99), padrão true.

alter table public.empresa_marketplace_config
  add column if not exists preco_igual_ifood boolean not null default true;

comment on column public.empresa_marketplace_config.preco_igual_ifood is
  'Só na linha da 99Food: true = preço do item na 99 segue o preço do canal iFood (produto_canal).';

create or replace function public.food99_preco_segue_ifood()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  c_ifood constant uuid := 'd4811153-e210-47b0-b910-ee0440914f60';
  c_food99 constant uuid := 'e11ec855-6936-410d-a56a-635adebfe595';
  v_empresa uuid;
  v_preco numeric;
begin
  select p.empresa_id into v_empresa from produtos p where p.id = NEW.produto_id;
  if not exists (select 1 from empresa_marketplace_config m
                  where m.empresa_id = v_empresa and m.marketplace_id = c_food99 and m.preco_igual_ifood) then
    return NEW;
  end if;

  if TG_WHEN = 'BEFORE' then
    -- linha da 99 criada/alterada: assume o preço do iFood, se houver
    if NEW.marketplace_id = c_food99 then
      select pc.preco into v_preco from produto_canal pc
       where pc.produto_id = NEW.produto_id and pc.marketplace_id = c_ifood;
      if v_preco is not null then
        NEW.preco := v_preco;
      end if;
    end if;
  else
    -- preço do iFood mudou: leva pra 99 (o trigger de sync da 99 enfileira o envio)
    if NEW.marketplace_id = c_ifood and NEW.preco is not null then
      update produto_canal set preco = NEW.preco
       where produto_id = NEW.produto_id and marketplace_id = c_food99
         and preco is distinct from NEW.preco;
    end if;
  end if;
  return NEW;
end $$;

drop trigger if exists trg_food99_preco_segue_ifood_antes on public.produto_canal;
create trigger trg_food99_preco_segue_ifood_antes
  before insert or update of preco on public.produto_canal
  for each row when (NEW.marketplace_id = 'e11ec855-6936-410d-a56a-635adebfe595')
  execute function public.food99_preco_segue_ifood();

drop trigger if exists trg_food99_preco_segue_ifood_depois on public.produto_canal;
create trigger trg_food99_preco_segue_ifood_depois
  after insert or update of preco on public.produto_canal
  for each row when (NEW.marketplace_id = 'd4811153-e210-47b0-b910-ee0440914f60')
  execute function public.food99_preco_segue_ifood();
