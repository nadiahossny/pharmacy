import { authenticated, corsHeaders, generateGemini, parseGeminiResponse } from "../_shared/gemini.ts";

const schema = { type: "OBJECT", properties: {
  source_app: { type: "STRING" }, offers: { type: "ARRAY", items: { type: "OBJECT", properties: {
    drug_name: { type: "STRING" }, drug_name_en: { type: "STRING" }, supplier_or_app_name: { type: "STRING" },
    discount_percentage: { type: "NUMBER", nullable: true }, net_price: { type: "NUMBER", nullable: true },
    public_price: { type: "NUMBER", nullable: true }, bonus_offer: { type: "STRING" }, confidence: { type: "NUMBER" },
  }, required: ["drug_name", "drug_name_en", "supplier_or_app_name", "bonus_offer", "confidence"] } },
}, required: ["source_app", "offers"] };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });
  try {
    if (req.method !== "POST") return json({ error: "POST required." }, 405);
    if (!await authenticated(req)) return json({ error: "Authenticated pharmacy session required." }, 401);
    const body = await req.json();
    const imageBase64 = String(body?.imageBase64 ?? "").replace(/^data:image\/[a-zA-Z0-9.+-]+;base64,/, "");
    const mimeType = String(body?.mimeType ?? "image/jpeg").toLowerCase().replace("image/jpg", "image/jpeg");
    if (!imageBase64 || imageBase64.length > 15 * 1024 * 1024) return json({ error: "Provide a valid image up to 10 MB." }, 400);
    if (!["image/png", "image/jpeg", "image/webp"].includes(mimeType)) return json({ error: "Unsupported image format. Upload PNG, JPEG, or WEBP." }, 400);
    const apiKey = Deno.env.get("GEMINI_API_KEY");
    if (!apiKey) return json({ error: "GEMINI_API_KEY is not configured." }, 503);
    const sourceHint = String(body?.sourceHint ?? "").trim();
    const prompt = `Read this Egyptian pharmaceutical supplier-app offer screenshot. Detect the supplier/app from its header or logo${sourceHint ? ` (hint: ${sourceHint})` : ""}. Extract only drug offer rows; ignore navigation bars, cart buttons and app chrome. Preserve the exact Arabic or English drug_name and its strength/form. Translate/transliterate each product into a normalized Latin drug_name_en for matching. Eastern Arabic numerals must be interpreted as numbers. Distinguish خصم (discount percentage), صافي (net price), جمهور (public price), and بونص (bonus terms such as 10+1). Return null for unseen numeric values, empty bonus_offer when absent, and confidence from 0 to 1.`;
    const upstream = await generateGemini({ apiKey, prompt, mimeType, imageBase64, schema });
    if (!upstream.ok) return json({ error: `Vision model request failed (${upstream.status}).` }, 502);
    return json(await parseGeminiResponse(upstream));
  } catch (e) { return json({ error: e instanceof Error ? e.message : "Offer parsing failed." }, 500); }
});
