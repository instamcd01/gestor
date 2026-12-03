// ia-uso-coletar — custo da OpenAI da atendente por loja (INARI, 04/12).
// Chamada: pg_cron (a cada 5 min) → pg_net com header `x-ia-uso` (segredo no Vault).
// Lê as execuções terminadas do robô da atendente no n8n, tira os tokens de cada chamada à OpenAI
// (Modelo = resposta; Ler foto; Transcrever áudio) e grava em ia_uso com a loja (Entrada.empresa_id).
// Execução já lida fica em ia_uso_execucoes (não lê de novo). Segredos: N8N_URL, N8N_API_KEY.
import { createClient } from "jsr:@supabase/supabase-js@2";

const WORKFLOWS = ["jJ1pRnb7TQDgIajk"]; // WhatsApp - 03 Atendente IA (INARI)
const N8N_URL = (Deno.env.get("N8N_URL") ?? "https://n8n.lukz.com.br").replace(/\/$/, "");
const N8N_KEY = Deno.env.get("N8N_API_KEY") ?? "";
const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

type Uso = { etapa: string; modelo: string; entrada: number; cache: number; saida: number; seq: number };

async function n8n(path: string) {
  const r = await fetch(`${N8N_URL}/api/v1${path}`, { headers: { "X-N8N-API-KEY": N8N_KEY, Accept: "application/json" } });
  if (!r.ok) throw new Error(`n8n ${path}: ${r.status}`);
  return await r.json();
}

// Tokens de uma execução. Modelo: tokenUsage do LangChain (sem cache). Foto/áudio: "usage" da OpenAI.
function extrair(runData: Record<string, any[]>, modeloResposta: string): Uso[] {
  const out: Uso[] = [];
  let seq = 0;
  for (const run of runData["Modelo"] ?? []) {
    for (const item of run?.data?.ai_languageModel?.[0] ?? []) {
      const t = item?.json?.tokenUsage;
      if (!t) continue;
      out.push({ etapa: "resposta", modelo: modeloResposta, entrada: t.promptTokens ?? 0, cache: 0, saida: t.completionTokens ?? 0, seq: seq++ });
    }
  }
  const nos: [string, string, string][] = [["Ler foto", "foto", "gpt-4.1"], ["Transcrever áudio", "audio", "gpt-4o-mini-transcribe"]];
  for (const [no, etapa, padrao] of nos) {
    let s = 0;
    for (const run of runData[no] ?? []) {
      for (const item of run?.data?.main?.[0] ?? []) {
        const j = item?.json ?? {};
        const u = j.usage;
        if (!u) continue;
        out.push({
          etapa,
          modelo: String(j.model ?? padrao).replace(/-\d{4}-\d{2}-\d{2}$/, ""),
          entrada: u.prompt_tokens ?? u.input_tokens ?? 0,
          cache: u.prompt_tokens_details?.cached_tokens ?? u.input_token_details?.cached_tokens ?? 0,
          saida: u.completion_tokens ?? u.output_tokens ?? 0,
          seq: s++,
        });
      }
    }
  }
  return out;
}

Deno.serve(async (req) => {
  const { data: ok } = await admin.rpc("ia_uso_conferir_segredo", { p_segredo: req.headers.get("x-ia-uso") ?? "" });
  if (!ok) return new Response("nao autorizado", { status: 401 });
  if (!N8N_KEY) return new Response("falta N8N_API_KEY", { status: 500 });

  const { data: precosRows } = await admin.from("ia_precos").select("*");
  const precos = new Map((precosRows ?? []).map((p: any) => [p.modelo, p]));
  const custo = (u: Uso) => {
    const p: any = precos.get(u.modelo);
    if (!p) return 0;
    const cachePreco = p.usd_entrada_cache_m ?? p.usd_entrada_m;
    return ((u.entrada - u.cache) * p.usd_entrada_m + u.cache * cachePreco + u.saida * p.usd_saida_m) / 1e6;
  };

  const resumo: Record<string, number> = { lidas: 0, registros: 0, erros: 0 };
  for (const wf of WORKFLOWS) {
    // modelo da resposta = o que está no nó "Modelo" hoje
    let modeloResposta = "gpt-4.1";
    try {
      const w = await n8n(`/workflows/${wf}`);
      const no = (w.nodes ?? []).find((n: any) => n.name === "Modelo");
      modeloResposta = no?.parameters?.model?.value ?? no?.parameters?.model ?? modeloResposta;
    } catch (_) { /* segue com o padrão */ }

    let cursor: string | null = null;
    for (let pagina = 0; pagina < 4; pagina++) {
      const lista: any = await n8n(`/executions?workflowId=${wf}&limit=100${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ""}`);
      const terminadas = (lista.data ?? []).filter((e: any) => e.finished || ["success", "error", "crashed"].includes(e.status));
      const ids = terminadas.map((e: any) => Number(e.id));
      if (!ids.length) break;
      const { data: jaLidas } = await admin.from("ia_uso_execucoes").select("n8n_execucao").in("n8n_execucao", ids);
      const lidas = new Set((jaLidas ?? []).map((r: any) => Number(r.n8n_execucao)));
      const novas = terminadas.filter((e: any) => !lidas.has(Number(e.id)));
      for (const e of novas) {
        try {
          const ex: any = await n8n(`/executions/${e.id}?includeData=true`);
          const runData = ex?.data?.resultData?.runData ?? {};
          const entrada = runData["Entrada"]?.[0]?.data?.main?.[0]?.[0]?.json ?? {};
          const usos = extrair(runData, modeloResposta);
          if (usos.length) {
            const linhas = usos.map((u) => ({
              empresa_id: entrada.empresa_id ?? null, conversa_id: entrada.conversa_id ?? null,
              origem: "atendente", etapa: u.etapa, modelo: u.modelo,
              tokens_entrada: u.entrada, tokens_cache: u.cache, tokens_saida: u.saida,
              custo_usd: Number(custo(u).toFixed(6)), n8n_execucao: Number(e.id), seq: u.seq,
              quando: ex.startedAt ?? e.startedAt,
            }));
            const { error } = await admin.from("ia_uso").upsert(linhas, { onConflict: "n8n_execucao,etapa,seq", ignoreDuplicates: true });
            if (error) throw error;
            resumo.registros += linhas.length;
          }
          const { error: e2 } = await admin.from("ia_uso_execucoes").upsert({ n8n_execucao: Number(e.id), workflow_id: wf });
          if (e2) throw e2;
          resumo.lidas++;
        } catch (err) {
          resumo.erros++;
          console.error("execucao", e.id, String(err));
        }
      }
      // página toda já lida → as mais antigas também já foram
      if (!novas.length || !lista.nextCursor) break;
      cursor = lista.nextCursor;
    }
  }
  return new Response(JSON.stringify(resumo), { headers: { "Content-Type": "application/json" } });
});
