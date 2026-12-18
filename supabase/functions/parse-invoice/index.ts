// Supabase Edge Function: parse-invoice
// Multimodal Vision OCR parser for Egyptian pharmaceutical distributor invoices
// and Nawakes (shortage) sheets powered by Google Gemini (gemini-2.5-flash).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.47.10";

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const ALLOWED_MIME_TYPES = new Set([
  "image/png",
  "image/jpeg",
  "image/jpg",
  "image/webp",
]);

const RESPONSE_SCHEMA = {
  type: "OBJECT",
  properties: {
    vendor_name: {
      type: "STRING",
      description:
        "Detected distributor or makhzan name (e.g., Pharma Overseas / فارما أوفرسيز, Ibn Sina Pharma / ابن سينا فارما, Eva Pharma / إيفا فارما, United / المتحدة للصيادلة, Multipharma / مالتي فارما, or local Makhzan name).",
    },
    invoice_reference: {
      type: "STRING",
      description: "Printed invoice or receipt number if visible, otherwise empty string.",
    },
    invoice_date: {
      type: "STRING",
      description: "Invoice date in YYYY-MM-DD format if visible, otherwise empty string.",
    },
    orientation_degrees: {
      type: "INTEGER",
      description: "Estimated clockwise rotation needed to make the image upright (0, 90, 180, or 270).",
    },
    rows: {
      type: "ARRAY",
      description: "Extracted pharmaceutical line items in top-to-bottom order.",
      items: {
        type: "OBJECT",
        properties: {
          code: {
            type: "STRING",
            description: "Distributor SKU, item code, or international barcode if present.",
          },
          item_name: {
            type: "STRING",
            description:
              "Exact drug/product name including concentration and dosage form (preserve Arabic/English text and exact strength like 500mg, 1g, 0.05%).",
          },
          quantity: {
            type: "NUMBER",
            description: "Ordered or billed pack quantity (الكمية / المطلوب).",
          },
          bonus: {
            type: "NUMBER",
            description: "Free bonus units/packs (البونص / مجاني). 0 if none.",
          },
          public_price: {
            type: "NUMBER",
            description: "Egyptian public retail price per pack in EGP (سعر الجمهور / سعر البيع). Null if absent.",
            nullable: true,
          },
          discount_pct: {
            type: "NUMBER",
            description: "Pharmacist discount percentage 0-100 (نسبة الخصم %). Null if absent.",
            nullable: true,
          },
          net_unit_cost: {
            type: "NUMBER",
            description: "Net pharmacist unit cost before bonus dilution in EGP (سعر الصيدلي / الصافي للوحدة). Null if absent.",
            nullable: true,
          },
          batch_number: {
            type: "STRING",
            description: "Batch / lot number (رقم التشغيلة) if present, else empty string.",
          },
          expiry: {
            type: "STRING",
            description: "Expiry date normalized to MM/YYYY (e.g. 08/2028) if present, else empty string.",
          },
          confidence: {
            type: "OBJECT",
            description: "Per-field OCR extraction confidence from 0.0 (unreadable guess) to 1.0 (crystal clear).",
            properties: {
              item_name: { type: "NUMBER" },
              quantity: { type: "NUMBER" },
              bonus: { type: "NUMBER" },
              public_price: { type: "NUMBER" },
              discount_pct: { type: "NUMBER" },
              net_unit_cost: { type: "NUMBER" },
              batch_number: { type: "NUMBER" },
              expiry: { type: "NUMBER" },
            },
            required: [
              "item_name",
              "quantity",
              "bonus",
              "public_price",
              "discount_pct",
              "net_unit_cost",
              "batch_number",
              "expiry",
            ],
          },
        },
        required: [
          "code",
          "item_name",
          "quantity",
          "bonus",
          "batch_number",
          "expiry",
          "confidence",
        ],
      },
    },
  },
  required: [
    "vendor_name",
    "invoice_reference",
    "invoice_date",
    "orientation_degrees",
    "rows",
  ],
};

const SYSTEM_PROMPT = `You are an expert Egyptian Pharmacy Invoice & Nawakes (Shortage) OCR engine.
Extract every pharmaceutical line item from scanned receipts, thermal/dot-matrix distributor invoices, or handwritten/printed shortage sheets from Egyptian distributors (Pharma Overseas / فارما أوفرسيز, Ibn Sina / ابن سينا فارما, Eva Pharma / إيفا فارما, United Company for Pharmacists UCP / المتحدة للصيادلة, Multipharma / مالتي فارما, Ramco, Sofico, and local Makhzan / مخزن أدوية).

Rules:
1. Handle rotated, skewed, creased, or faint dot-matrix receipts accurately. Convert Eastern Arabic numerals (٠١٢٣٤٥٦٧٨٩) to standard digits (0123456789).
2. Preserve exact drug concentrations and strengths (e.g. distinguish 500mg vs 1g, 0.025% vs 0.05%, 160/12.5 vs 160/25). Never guess a concentration if blurred — lower item_name confidence instead.
3. Ignore header banners, company phone numbers, tax registration footers, subtotal/total summary lines, and page numbers.
4. Distinguish clearly between:
   - Public Price (سعر الجمهور / جمهور / سعر البيع)
   - Pharmacist Discount % (الخصم / خصم الصيدلي)
   - Net Unit Cost (سعر الصيدلي / الصافي للعلبة) — Note: if only line total (إجمالي الصافي) is printed, divide by quantity (excluding bonus) to report net_unit_cost per pack.
   - Quantity (الكمية / العدد / المطلوب) vs Bonus (البونص / هدايا / مجاني). Note notations like "10+2" mean quantity=10, bonus=2.
5. Normalize expiry dates (الصلاحية / Exp) to MM/YYYY (e.g., "28/09" or "09-28" or "2028/09" -> "09/2028").
6. Report realistic per-field confidence scores in [0.0, 1.0]. Any smudged, handwritten, or uncertain number MUST receive confidence < 0.75 so the pharmacist is alerted to verify it.`;

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      status: 405,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }

  try {
    const authHeader = req.headers.get("Authorization");
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";

    if (!authHeader || !supabaseUrl || !supabaseAnonKey) {
      return new Response(
        JSON.stringify({ error: "Missing authentication context." }),
        {
          status: 401,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    // Verify authenticated Supabase user
    const supabase = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    });
    const {
      data: { user },
      error: authError,
    } = await supabase.auth.getUser();
    if (authError || !user) {
      return new Response(
        JSON.stringify({ error: "Authenticated pharmacy session required." }),
        {
          status: 401,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const geminiApiKey = Deno.env.get("GEMINI_API_KEY");
    if (!geminiApiKey) {
      return new Response(
        JSON.stringify({
          error:
            "GEMINI_API_KEY is not configured in Supabase Edge Function secrets.",
        }),
        {
          status: 503,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const body = await req.json();
    const rawBase64 = String(body?.imageBase64 ?? "").replace(
      /^data:image\/[a-zA-Z0-9.+-]+;base64,/,
      "",
    );
    const mimeType = String(body?.mimeType ?? "image/jpeg").toLowerCase();
    const mode = String(body?.mode ?? "vendor_invoice");
    const vendorHint = String(body?.vendorHint ?? "").trim();

    if (!rawBase64 || rawBase64.length > 15 * 1024 * 1024) {
      return new Response(
        JSON.stringify({
          error: "Provide a valid base64 image up to 10 MB.",
        }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }
    const normalizedMime = mimeType === "image/jpg" ? "image/jpeg" : mimeType;
    if (!ALLOWED_MIME_TYPES.has(mimeType)) {
      return new Response(
        JSON.stringify({
          error: "Unsupported image format. Upload PNG, JPEG, or WEBP.",
        }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const model = Deno.env.get("GEMINI_MODEL") || "gemini-2.5-flash";
    const modeContext =
      mode === "nawakes"
        ? "This image is a pharmacy Nawakes (shortages / نواقص) request list. Focus on item names, codes, requested quantities, public prices if shown, and preferred vendor."
        : "This image is a pharmaceutical distributor purchase invoice / makhzan receipt (فاتورة مشتريات مخزن / شركة توزيع). Extract all columns including Qty, Bonus, Public Price, Discount %, Net Unit Cost, Batch, and Expiry.";
    const hintContext = vendorHint
      ? `Pharmacist vendor hint: ${vendorHint}.`
      : "";

    const geminiUrl = `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(
      model,
    )}:generateContent`;

    const geminiRes = await fetch(geminiUrl, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "x-goog-api-key": geminiApiKey,
      },
      body: JSON.stringify({
        systemInstruction: {
          parts: [{ text: SYSTEM_PROMPT }],
        },
        contents: [
          {
            role: "user",
            parts: [
              { text: `${modeContext} ${hintContext}`.trim() },
              {
                inlineData: {
                  mimeType: normalizedMime,
                  data: rawBase64,
                },
              },
            ],
          },
        ],
        generationConfig: {
          temperature: 0.1,
          responseMimeType: "application/json",
          responseSchema: RESPONSE_SCHEMA,
        },
      }),
    });

    if (!geminiRes.ok) {
      const errText = await geminiRes.text();
      return new Response(
        JSON.stringify({
          error: `Vision model request failed (${geminiRes.status}).`,
          details: errText.slice(0, 400),
        }),
        {
          status: 502,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const payload = await geminiRes.json();
    const textOut =
      payload?.candidates?.[0]?.content?.parts?.[0]?.text ?? "{}";
    const parsed = JSON.parse(textOut);

    return new Response(JSON.stringify(parsed), {
      status: 200,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (err) {
    return new Response(
      JSON.stringify({
        error: err instanceof Error ? err.message : "Invoice OCR failed.",
      }),
      {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }
});
