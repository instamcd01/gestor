// Redes Sociais do Gestor: publica no Instagram o que está APROVADO e na hora, e
// guarda o que saiu no perfil (constância e resultados da tela Redes Sociais).
//
// Chamado pelo pg_cron com o header `x-guias-segredo` (mesmo segredo do Vault da
// função guias-rascunho; o token do Instagram de cada loja também é o dela).
//   {}                  → publica os vencidos (a cada 2 min)
//   {"sincronizar":true}→ lê posts, stories e seguidores (a cada hora)
//   {"ensaio":"<id>"}   → a Meta baixa e valida a mídia do post, NADA é publicado
//
// Vídeo demora pra Meta processar: o contêiner fica gravado no post e a próxima
// chamada continua dele. Depois do media_publish nunca repete: erro ali pode ser
// só a resposta que se perdeu, e repetir postaria duas vezes.
import { createClient } from "jsr:@supabase/supabase-js@2";

const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});
const GRAPH = "https://graph.facebook.com/v23.0";
const MAX_TENTATIVAS = 15; // vídeo em processamento conta uma por chamada
const ESPERA_MS = 40_000;

type Conta = { empresa_id: string; ig_id: string; token: string | null; publicar_ativo: boolean };
type Post = {
  id: string;
  empresa_id: string;
  grupo_id: string;
  canal: "stories" | "feed" | "status";
  titulo: string | null;
  midia_url: string;
  midia_tipo: "imagem" | "video";
  midias_extra: string[] | null; // carrossel: imagens depois da capa
  copy_texto: string | null;
  meta_container_id: string | null;
  tentativas: number;
};

const json = (corpo: unknown, status = 200) =>
  new Response(JSON.stringify(corpo), { status, headers: { "Content-Type": "application/json" } });

class ErroMeta extends Error {
  constructor(msg: string, readonly passageiro: boolean) {
    super(msg);
  }
}

async function graph<T>(caminho: string, metodo: "GET" | "POST", params: Record<string, string>, token: string): Promise<T> {
  const corpo = new URLSearchParams({ ...params, access_token: token });
  let r: Response;
  try {
    r = metodo === "GET"
      ? await fetch(`${GRAPH}${caminho}?${corpo}`, { signal: AbortSignal.timeout(30_000) })
      : await fetch(`${GRAPH}${caminho}`, { method: "POST", body: corpo, signal: AbortSignal.timeout(30_000) });
  } catch {
    throw new ErroMeta("O Instagram não respondeu.", true);
  }
  const j = await r.json().catch(() => ({}));
  if (!r.ok || j.error) {
    const e = j.error ?? {};
    throw new ErroMeta(String(e.error_user_msg ?? e.message ?? `erro ${r.status}`), r.status >= 500 || e.is_transient === true);
  }
  return j as T;
}

/** Um contêiner por imagem, um de cada vez (rajada faz a Meta restringir a conta), e o que junta todos. */
async function criarCarrossel(p: Post, c: Conta): Promise<{ id: string }> {
  const itens: string[] = [];
  for (const url of [p.midia_url, ...p.midias_extra!]) {
    const { id } = await graph<{ id: string }>(`/${c.ig_id}/media`, "POST", { image_url: url, is_carousel_item: "true" }, c.token!);
    if (!(await esperarPronto(id, c.token!))) throw new ErroMeta("O Instagram demorou pra processar uma imagem do carrossel.", true);
    itens.push(id);
  }
  return graph<{ id: string }>(`/${c.ig_id}/media`, "POST", {
    media_type: "CAROUSEL",
    children: itens.join(","),
    caption: p.copy_texto ?? "",
  }, c.token!);
}

function criarContainer(p: Post, c: Conta): Promise<{ id: string }> {
  if (p.canal === "feed" && p.midias_extra?.length) return criarCarrossel(p, c);
  const video = p.midia_tipo === "video";
  const params: Record<string, string> = video ? { video_url: p.midia_url } : { image_url: p.midia_url };
  if (p.canal === "stories") params.media_type = "STORIES";
  else {
    if (video) {
      params.media_type = "REELS";
      params.share_to_feed = "true";
    }
    params.caption = p.copy_texto ?? "";
  }
  return graph<{ id: string }>(`/${c.ig_id}/media`, "POST", params, c.token!);
}

/** true = pronto; false = ainda processando. */
async function esperarPronto(container: string, token: string): Promise<boolean> {
  const fim = Date.now() + ESPERA_MS;
  for (;;) {
    const s = await graph<{ status_code?: string; status?: string }>(`/${container}`, "GET", { fields: "status_code,status" }, token);
    if (s.status_code === "FINISHED") return true;
    if (s.status_code === "ERROR" || s.status_code === "EXPIRED") {
      throw new ErroMeta(`O Instagram recusou a mídia: ${s.status ?? s.status_code}`, false);
    }
    if (Date.now() > fim) return false;
    await new Promise((r) => setTimeout(r, 4000));
  }
}

async function atualizar(id: string, campos: Record<string, unknown>) {
  const { error } = await admin.from("posts_conteudo").update(campos).eq("id", id);
  if (error) throw new Error(`gravar post ${id}: ${error.message}`);
}

async function falhou(p: Post, erro: string) {
  await atualizar(p.id, { status: "erro", erro: erro.slice(0, 400), meta_container_id: null });
  await admin.from("notificacoes").insert({
    empresa_id: p.empresa_id,
    tipo: "social_erro",
    titulo: "Um post não saiu no Instagram",
    mensagem: `"${p.titulo ?? "Post"}": ${erro}`.slice(0, 300),
    entidade_tipo: "posts_conteudo",
    entidade_id: p.grupo_id,
  });
}

async function publicar(p: Post, c: Conta | undefined) {
  if (!c?.token) {
    await falhou(p, "O Instagram da loja não está conectado.");
    return { id: p.id, erro: "sem conta" };
  }
  let container = p.meta_container_id;
  try {
    if (!container) {
      container = (await criarContainer(p, c)).id;
      await atualizar(p.id, { meta_container_id: container });
    }
    if (!(await esperarPronto(container, c.token))) {
      if (p.tentativas >= MAX_TENTATIVAS) throw new ErroMeta("O Instagram demorou demais pra processar o vídeo.", false);
      await atualizar(p.id, { status: "aprovado" });
      return { id: p.id, processando: true };
    }
  } catch (e) {
    if (e instanceof ErroMeta && e.passageiro && p.tentativas < MAX_TENTATIVAS) {
      await atualizar(p.id, { status: "aprovado" });
      return { id: p.id, denovo: e.message };
    }
    await falhou(p, (e as Error).message);
    return { id: p.id, erro: (e as Error).message };
  }

  let midia: string;
  try {
    midia = (await graph<{ id: string }>(`/${c.ig_id}/media_publish`, "POST", { creation_id: container }, c.token)).id;
  } catch (e) {
    const msg = `${(e as Error).message} Confira no Instagram se saiu antes de tentar de novo.`;
    await falhou(p, msg);
    return { id: p.id, erro: msg };
  }
  const agora = new Date().toISOString();
  await atualizar(p.id, { status: "publicado", publicado_em: agora, meta_publicacao_id: midia, erro: null });
  // já conta na constância, sem esperar a sincronização da próxima hora
  await admin.from("social_instagram_posts").upsert({
    empresa_id: p.empresa_id,
    ig_media_id: midia,
    tipo: p.canal === "stories" ? "story" : p.midia_tipo === "video" ? "reels" : "feed",
    legenda: p.canal === "feed" ? p.copy_texto : p.titulo,
    capa_url: p.midia_tipo === "imagem" ? p.midia_url : null,
    publicado_em: agora,
  });
  return { id: p.id, publicado: midia };
}

type MidiaIg = {
  id: string;
  caption?: string;
  media_product_type?: string;
  permalink?: string;
  timestamp: string;
  like_count?: number;
  comments_count?: number;
};

async function sincronizar(c: Conta) {
  if (!c.token) return { empresa: c.empresa_id, pulado: "sem token" };
  try {
    const campos = "id,caption,media_product_type,permalink,timestamp,like_count,comments_count";
    const [perfil, feed, stories] = await Promise.all([
      graph<{ followers_count?: number }>(`/${c.ig_id}`, "GET", { fields: "followers_count" }, c.token),
      graph<{ data: MidiaIg[] }>(`/${c.ig_id}/media`, "GET", { fields: campos, limit: "50" }, c.token),
      graph<{ data: MidiaIg[] }>(`/${c.ig_id}/stories`, "GET", { fields: "id,caption,permalink,timestamp", limit: "50" }, c.token),
    ]);
    const agora = new Date().toISOString();
    const linha = (m: MidiaIg, tipo: string) => ({
      empresa_id: c.empresa_id,
      ig_media_id: m.id,
      tipo,
      permalink: m.permalink ?? null,
      publicado_em: new Date(m.timestamp).toISOString(),
      atualizado_em: agora,
    });
    const doFeed = (feed.data ?? []).map((m) => ({
      ...linha(m, m.media_product_type === "REELS" ? "reels" : "feed"),
      legenda: m.caption ?? null,
      curtidas: m.like_count ?? null,
      comentarios: m.comments_count ?? null,
    }));
    const dosStories = (stories.data ?? []).map((m) => linha(m, "story"));
    for (const linhas of [doFeed, dosStories]) {
      if (!linhas.length) continue;
      const { error } = await admin.from("social_instagram_posts").upsert(linhas);
      if (error) throw new Error(error.message);
    }
    await admin.from("social_config")
      .update({ seguidores: perfil.followers_count ?? null, sincronizado_em: agora, erro_sincronizacao: null })
      .eq("empresa_id", c.empresa_id);
    return { empresa: c.empresa_id, feed: doFeed.length, stories: dosStories.length, seguidores: perfil.followers_count };
  } catch (e) {
    const erro = (e as Error).message.slice(0, 300);
    await admin.from("social_config").update({ erro_sincronizacao: erro }).eq("empresa_id", c.empresa_id);
    return { empresa: c.empresa_id, erro };
  }
}

Deno.serve(async (req) => {
  const { data: ok } = await admin.rpc("guias_conferir_segredo", { p_segredo: req.headers.get("x-guias-segredo") ?? "" });
  if (!ok) return json({ erro: "não autorizado" }, 401);
  const corpo = await req.json().catch(() => ({}));

  const { data, error } = await admin.rpc("social_contas");
  if (error) return json({ erro: error.message }, 500);
  const contas = (data ?? []) as Conta[];

  if (corpo.sincronizar) return json({ resultados: await Promise.all(contas.map(sincronizar)) });

  if (corpo.ensaio) {
    const { data: p, error: e } = await admin.from("posts_conteudo").select().eq("id", corpo.ensaio).single();
    if (e) return json({ erro: e.message }, 404);
    const c = contas.find((x) => x.empresa_id === p.empresa_id);
    if (!c?.token) return json({ erro: "sem conta" }, 400);
    try {
      const { id } = await criarContainer(p as Post, c);
      return json({ ensaio: true, container: id, pronto: await esperarPronto(id, c.token) });
    } catch (err) {
      return json({ ensaio: true, erro: (err as Error).message });
    }
  }

  const { data: vencidos, error: e2 } = await admin.rpc("social_reservar_vencidos", { p_limite: 3 });
  if (e2) return json({ erro: e2.message }, 500);
  const resultados = await Promise.all(
    ((vencidos ?? []) as Post[]).map((p) =>
      publicar(p, contas.find((c) => c.empresa_id === p.empresa_id)).catch((e) => {
        console.error("[social-publicar]", p.id, e);
        return { id: p.id, erro: (e as Error).message };
      })
    ),
  );
  return json({ resultados });
});
