// Confirms an online payment with Paystack, then marks the order as paid.
// Called by the checkout page after the Paystack window reports a successful payment.
//
// Secret to set in Supabase (Edge Functions > Secrets), never in the website code:
//   PAYSTACK_SECRET_KEY   your Paystack secret key (sk_test_... while testing, sk_live_... when live)
//
// The order is marked paid only if Paystack says the payment succeeded and the amount matches the order total.

import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "Method not allowed" }, 405);

  let reference = "";
  try {
    reference = String((await req.json()).reference || "").trim();
  } catch {
    return json({ ok: false, error: "Bad request" }, 400);
  }
  if (!/^SH-[A-Z0-9]+$/.test(reference)) return json({ ok: false, error: "Unknown order" }, 400);

  // Ask Paystack directly. Never trust the browser's word that the payment succeeded.
  const paystackRes = await fetch(
    `https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`,
    { headers: { Authorization: `Bearer ${Deno.env.get("PAYSTACK_SECRET_KEY")}` } },
  );
  const paystack = await paystackRes.json().catch(() => null);
  const tx = paystack?.data;
  if (!paystackRes.ok || !tx) return json({ ok: false, error: "Could not confirm the payment yet." }, 502);
  if (tx.status !== "success") {
    return json({ ok: false, error: "Payment was not completed.", status: tx.status }, 402);
  }
  if (tx.currency !== "KES") return json({ ok: false, error: "Unexpected currency." }, 400);

  // Paystack amounts are in cents (KES x 100).
  const amount = Number(tx.amount) / 100;

  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );
  const { data, error } = await supabase.rpc("mark_order_paid", { p_order: reference, p_amount: amount });
  if (error) {
    console.error(error);
    return json({ ok: false, error: error.message }, 400);
  }
  return json({ ok: true, result: data });
});
