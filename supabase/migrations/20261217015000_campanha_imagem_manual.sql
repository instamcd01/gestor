-- Campanha manual com imagem (Lucas, 17/12): ao tocar em enviar, o Gestor (Windows) copia esta imagem
-- pra área de transferência e abre o WhatsApp com o texto; na conversa é só Ctrl+V e Enter.
alter table campanhas_ativacao add column if not exists imagem_manual_url text;

update campanhas_ativacao
   set imagem_manual_url = 'https://dwswpwxnzjgoohucngbb.supabase.co/storage/v1/object/public/conteudo-social/3bce0e24-2868-49f3-a9dd-eed921ffc8e4/campanhas/ensaio-exemplo-familia.jpg'
 where origem_sistema = 'ensaio_natal_teste_2026';
