// Sends the queued SMS messages (public.sms_outbox) through Africa's Talking.
// Runs every minute from a scheduled job (supabase/sms-sender.sql).
//
// Secrets to set in Supabase (Edge Functions > Secrets), never in the website code:
//   AT_USERNAME      your Africa's Talking username (use "sandbox" for testing)
//   AT_API_KEY       your Africa's Talking API key
//   AT_SENDER_ID     the approved sender name (optional; leave unset to use the default)
//   AT_SANDBOX       "true" while testing with the sandbox, otherwise leave unset
//   SMS_CRON_SECRET  a long random text; the scheduled job sends it so only the job can run this
//
// The service role key and project URL are provided to the function automatically.

import { createClient } from "npm:@supabase/supabase-js@2";

const AT_USERNAME = Deno.env.get("AT_USERNAME") ?? "";
const AT_API_KEY = Deno.env.get("AT_API_KEY") ?? "";
const AT_SENDER_ID = Deno.env.get("AT_SENDER_ID") ?? "";
const AT_URL = Deno.env.get("AT_SANDBOX") === "true"
  ? "https://api.sandbox.africastalking.com/version1/messaging"
  : "https://api.africastalking.com/version1/messaging";
const MAX_ATTEMPTS = 3;

// Turns 0792 538 581, 254792538581 or +254792538581 into +254792538581. Returns null if unusable.
function toKenyaNumber(raw: string): string | null {
  const digits = (raw || "").replace(/[\s()-]/g, "");
  if (/^\+254\d{9}$/.test(digits)) return digits;
  if (/^254\d{9}$/.test(digits)) return "+" + digits;
  if (/^0\d{9}$/.test(digits)) return "+254" + digits.slice(1);
  return null;
}

Deno.serve(async (req) => {
  if (req.headers.get("x-cron-secret") !== Deno.env.get("SMS_CRON_SECRET")) {
    return new Response("Forbidden", { status: 403 });
  }

  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  const { data: rows, error } = await supabase
    .from("sms_outbox")
    .select("*")
    .eq("status", "queued")
    .lt("attempts", MAX_ATTEMPTS)
    .order("id")
    .limit(20);
  if (error) return new Response(error.message, { status: 500 });

  let sent = 0;
  let failed = 0;

  for (const row of rows ?? []) {
    const to = toKenyaNumber(row.phone);
    let problem = "";

    if (!to) {
      problem = "Invalid phone number";
    } else {
      try {
        const body = new URLSearchParams({ username: AT_USERNAME, to, message: row.message });
        if (AT_SENDER_ID) body.set("from", AT_SENDER_ID);
        const res = await fetch(AT_URL, {
          method: "POST",
          headers: {
            apiKey: AT_API_KEY,
            Accept: "application/json",
            "Content-Type": "application/x-www-form-urlencoded",
          },
          body,
        });
        const json = await res.json();
        const recipient = json?.SMSMessageData?.Recipients?.[0];
        if (recipient && recipient.status === "Success") {
          await supabase.from("sms_outbox").update({
            status: "sent",
            sent_at: new Date().toISOString(),
            attempts: row.attempts + 1,
            error: null,
          }).eq("id", row.id);
          sent++;
          continue;
        }
        problem = recipient?.status || json?.SMSMessageData?.Message || `HTTP ${res.status}`;
      } catch (err) {
        problem = String(err);
      }
    }

    // Keep the message queued for another try, until it has failed MAX_ATTEMPTS times.
    const attempts = row.attempts + 1;
    await supabase.from("sms_outbox").update({
      status: attempts >= MAX_ATTEMPTS ? "failed" : "queued",
      attempts,
      error: problem,
    }).eq("id", row.id);
    failed++;
  }

  return Response.json({ sent, failed });
});
