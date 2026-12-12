-- A view pública catalogo_empresas_publico chama loja_proxima_abertura (pausa_ativa.volta);
-- função em view é checada com o papel de quem consulta (anon no site). Sem isso o site
-- inteiro deu 404 de 11h44 a 12h21 de 12/12 (getEmpresaPorSlug voltava null).
grant execute on function public.loja_proxima_abertura(uuid) to anon, authenticated;
