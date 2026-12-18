import { createClient } from "https://esm.sh/@supabase/supabase-js@2.47.10";

export const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export async function authenticated(req: Request): Promise<boolean> {
  const header = req.headers.get("Authorization");
  if (!header) return false;
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: header } } });
  const { data: { user }, error } = await supabase.auth.getUser();
  return !error && !!user;
}

export async function generateGemini(args: { apiKey: string; model?: string; prompt: string; mimeType: string; imageBase64: string; schema: Record<string, unknown>; system?: string }): Promise<Response> {
  const model = args.model || Deno.env.get("GEMINI_MODEL") || "gemini-2.5-flash";
  return fetch(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent`, {
    method: "POST", headers: { "Content-Type": "application/json", "x-goog-api-key": args.apiKey },
    body: JSON.stringify({ ...(args.system ? { systemInstruction: { parts: [{ text: args.system }] } } : {}), contents: [{ role: "user", parts: [{ text: args.prompt }, { inlineData: { mimeType: args.mimeType, data: args.imageBase64 } }] }], generationConfig: { temperature: 0.1, responseMimeType: "application/json", responseSchema: args.schema } }),
  });
}

export function parseGeminiResponse(res: Response) { return res.json().then((x) => JSON.parse(x?.candidates?.[0]?.content?.parts?.[0]?.text ?? "{}")); }
