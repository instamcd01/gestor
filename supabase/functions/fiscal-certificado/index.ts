// INARI: a loja envia o próprio certificado A1 (.pfx + senha) pelo Gestor
// (Finanças › Nota Fiscal). Esta função só descobre a loja de quem está
// logado e repassa ao emissor (inari-fiscal /certificado), que abre o
// arquivo, confere validade/e-CNPJ, guarda cert/chave no Vault
// (fiscal_salvar_certificado) e testa na Sefaz. O .pfx e a senha não são
// gravados em lugar nenhum.

import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ ok: false, mensagem: "Método não permitido." }, 405);

  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const usuario = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    });
    const { data: empresaId } = await usuario.rpc("get_empresa_id");
    if (!empresaId) return json({ ok: false, mensagem: "Faça login de novo." }, 401);

    const { pfx_base64, senha } = await req.json();
    if (typeof pfx_base64 !== "string" || pfx_base64.length < 500 || pfx_base64.length > 60000) {
      return json({ ok: false, mensagem: "Arquivo inválido: envie o certificado A1 (.pfx ou .p12)." }, 400);
    }

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const segredo = async (nome: string) => {
      const { data, error } = await admin.rpc("obter_segredo", { nome });
      if (error || !data) throw new Error(`Segredo ${nome} ausente.`);
      return data as string;
    };
    const [fiscalUrl, token] = await Promise.all([segredo("inari_fiscal_url"), segredo("inari_fiscal_token")]);

    const r = await fetch(`${fiscalUrl.replace(/\/$/, "")}/certificado`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` },
      body: JSON.stringify({ empresa_id: empresaId, pfx_base64, senha: String(senha ?? "") }),
    });
    const texto = await r.text();
    let dados: Record<string, unknown>;
    try {
      dados = JSON.parse(texto);
    } catch {
      dados = { ok: false, mensagem: "O emissor não respondeu agora. Tente de novo em alguns minutos." };
    }
    // Erro da loja (senha errada, vencido...) volta como 200 com ok:false pro app mostrar a frase.
    return json(dados, r.ok || r.status === 422 ? 200 : 502);
  } catch (e) {
    const msg = String(e instanceof Error ? e.message : e);
    return json({ ok: false, mensagem: /BEGIN/.test(msg) ? "Erro interno." : msg.slice(0, 300) }, 500);
  }
});
