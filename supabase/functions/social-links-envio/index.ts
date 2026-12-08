// Links temporários (2 h) pra subir artes feitas em lote no PC (tools/gerar_artes_test.dart)
// no bucket conteudo-social, sem abrir permissão pública de envio. Só responde com o
// segredo do Vault (mesmo da social-publicar).
//   {"empresa_id":"<uuid>","arquivos":["natal26-09.jpg"]} → [{arquivo, envio, publico}]
import { createClient } from "jsr:@supabase/supabase-js@2";

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

Deno.serve(async (req) => {
  const { data: ok } = await admin.rpc("guias_conferir_segredo", { p_segredo: req.headers.get("x-guias-segredo") ?? "" });
  if (!ok) return Response.json({ erro: "não autorizado" }, { status: 401 });
  const { empresa_id, arquivos } = await req.json().catch(() => ({}));
  if (!/^[0-9a-f-]{36}$/.test(empresa_id ?? "") || !Array.isArray(arquivos) || arquivos.length > 60 ||
    !arquivos.every((a) => /^[\w-]+\.(jpg|mp4)$/.test(a))) {
    return Response.json({ erro: "corpo inválido" }, { status: 400 });
  }
  const bucket = admin.storage.from("conteudo-social");
  const links = [];
  for (const arquivo of arquivos) {
    const caminho = `${empresa_id}/social/${arquivo}`;
    const { data, error } = await bucket.createSignedUploadUrl(caminho);
    if (error) return Response.json({ erro: `${arquivo}: ${error.message}` }, { status: 500 });
    links.push({ arquivo, envio: data.signedUrl, publico: bucket.getPublicUrl(caminho).data.publicUrl });
  }
  return Response.json(links);
});
