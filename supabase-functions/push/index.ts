// Função "push": gera as chaves, entrega a chave pública e envia os avisos.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-push-key", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

async function config() {
  let { data } = await sb.from("push_config").select("*").eq("id", 1).maybeSingle();
  if (!data) {
    const k = webpush.generateVAPIDKeys();
    await sb.from("push_config").insert({ id: 1, publica: k.publicKey, privada: k.privateKey, segredo: crypto.randomUUID() + crypto.randomUUID() });
    ({ data } = await sb.from("push_config").select("*").eq("id", 1).single());
  }
  return data!;
}

const DIAS = ["domingo", "segunda", "terça", "quarta", "quinta", "sexta", "sábado"];
function diaTxt(d: string) { const [y, m, dd] = d.split("-").map(Number); return DIAS[new Date(y, m - 1, dd).getDay()] + ", " + String(dd).padStart(2, "0") + "/" + String(m).padStart(2, "0"); }

async function enviar(cfg: { publica: string; privada: string }, subs: any[], payload: unknown) {
  webpush.setVapidDetails("mailto:aviso@agenda-taxi.app", cfg.publica, cfg.privada);
  let ok = 0;
  await Promise.all(subs.map(async (s) => {
    try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify(payload)); ok++; }
    catch (e: any) { if (e?.statusCode === 404 || e?.statusCode === 410) await sb.from("push_subs").delete().eq("id", s.id); }
  }));
  return ok;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  if (req.method !== "POST") return json({ erro: "metodo" }, 405);
  let body: any = {}; try { body = await req.json(); } catch (_) { /* vazio */ }
  const cfg = await config();

  if (body.acao === "chave") return json({ publica: cfg.publica });

  if (req.headers.get("x-push-key") !== cfg.segredo) return json({ erro: "nao_autorizado" }, 401);
  const { data: p } = await sb.from("pedidos").select("*").eq("id", body.pedido_id).maybeSingle();
  if (!p) return json({ erro: "pedido" }, 404);
  const { data: v } = await sb.from("viagens").select("data").eq("id", p.viagem_id).maybeSingle();
  const t = v?.data || {};
  const quando = diaTxt(p.data) + (t.hora ? " às " + t.hora : "");
  const rota = (t.de || "?") + " → " + (t.para || "?");

  if (body.acao === "novo") {
    const { data: eq } = await sb.from("profiles").select("id").eq("ativo", true).in("role", ["admin", "atendente"]);
    const ids = [...new Set([p.dono, ...(eq || []).map((x: any) => x.id)])];
    const { data: subs } = await sb.from("push_subs").select("*").in("user_id", ids);
    const n = await enviar(cfg, subs || [], { titulo: "Novo pedido de vaga", texto: p.nome + " · " + quando + " · " + rota, url: "./", tag: "pedido-" + p.id });
    return json({ enviados: n });
  }
  if (body.acao === "status") {
    const { data: subs } = await sb.from("push_subs").select("*").eq("pedido_id", p.id);
    const ok = p.status === "aprovado";
    const n = await enviar(cfg, subs || [], {
      titulo: ok ? "Vaga confirmada ✅" : "Pedido não confirmado",
      texto: ok ? quando + " · " + rota + ". Sua vaga está garantida." : quando + ". Não foi possível. Abra o link e escolha outra viagem.",
      url: "./reservar.html?u=" + p.dono, tag: "pedido-" + p.id });
    return json({ enviados: n });
  }
  return json({ erro: "acao" }, 400);
});
