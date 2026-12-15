// Reels agendados no servidor de vídeos (motor da Hype), pra agenda de Redes Sociais do Gestor mostrar só pra
// consulta. Quem publica é o motor da Hype; aqui não se muda nada.
// Acesso: usuário logado; a leitura de social_config passa pela RLS (dono/gerente da própria loja).
// Segredos da função: HYPE_APROVACAO_SEGREDO (o mesmo do motor) e HYPE_URL_PUBLICA (opcional).
import { createClient } from "jsr:@supabase/supabase-js@2";

const URL_HYPE = (Deno.env.get("HYPE_URL_PUBLICA") ?? "https://hype.lukz.com.br").replace(/\/$/, "");
const SEGREDO = Deno.env.get("HYPE_APROVACAO_SEGREDO") ?? "";
// Só o que vai sair ou já saiu. 'aguardando'/'refazer'/'ajustando' ainda dependem de aprovação no WhatsApp.
const MOSTRAR = new Set(["aprovado", "musica", "publicado", "erro"]);

type Item = {
  id: string; titulo?: string; quando: string; situacao: string; tipo?: string; erro?: string; storyDe?: string;
  video?: string; // link assinado do vídeo (o motor manda desde 15/12)
};

Deno.serve(async (req) => {
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return Response.json({ erro: "não autorizado" }, { status: 401 });
  const usuario = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: auth } },
    auth: { persistSession: false },
  });
  const { data: config, error } = await usuario.from("social_config").select("hype_cliente").maybeSingle();
  if (error) return Response.json({ erro: error.message }, { status: 500 });
  const cliente = config?.hype_cliente as string | null | undefined;
  if (!cliente || !SEGREDO) return Response.json([]);

  const r = await fetch(`${URL_HYPE}/api/aprovacao/${encodeURIComponent(cliente)}/agenda`, {
    headers: { "x-hype-segredo": SEGREDO },
    signal: AbortSignal.timeout(8000),
  }).catch(() => null);
  if (!r?.ok) return Response.json({ erro: `servidor de vídeos: ${r?.status ?? "sem resposta"}` }, { status: 502 });

  const desde = Date.now() - 15 * 86_400_000;
  const itens = ((await r.json()) as Item[])
    // o story automático de cada Reels não entra: ele sai junto com o Reels
    .filter((i) => MOSTRAR.has(i.situacao) && !i.storyDe && new Date(i.quando).getTime() >= desde)
    .map((i) => ({
      id: i.id,
      titulo: i.titulo ?? "Reels",
      quando: i.quando,
      situacao: i.situacao,
      tipo: i.tipo ?? "reels",
      erro: i.erro ?? null,
      video: i.video ?? null,
    }));
  return Response.json(itens);
});
