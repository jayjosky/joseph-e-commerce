// Supabase connection. Fill these in after creating the project
// (Supabase dashboard > Project Settings > API).
// The URL and the "anon" (publishable) key are safe to be public: the rules in
// supabase/schema.sql decide what each visitor can read and write.
// Leave them empty to run the site with the built-in catalogue and browser-only orders.
const BACKEND = {
  url: "https://pneobqhebdmwiarfdtsw.supabase.co",
  anonKey: "sb_publishable_8FnAF27bYpSSCkTWiN-D1w_ms3O9xud",
};

// Email notifications through EmailJS (emailjs.com). Fill these in from the EmailJS dashboard.
// The public key is safe to be public. Leave the IDs empty to turn emails off.
//   ownerTemplateId: the template that emails the shop owner. Set its "To" to the owner's inbox
//                    in the EmailJS template settings, so the address isn't in this code.
//                    Variables used: {{subject}}, {{message}}, {{reply_to}}.
//   customerTemplateId: the template that emails the customer. Set its "To" to {{to_email}}.
//                       Variables used: {{to_email}}, {{subject}}, {{message}}.
const EMAILJS = {
  publicKey: "SWv_Ugq0o0h1RUvEZ",
  serviceId: "service_ps4lim4",
  ownerTemplateId: "template_kba2mt4",
  customerTemplateId: "template_bzji5he",
};

// Online payment with Paystack (paystack.com). The public key is safe to be public.
// Leave it empty to hide the "Pay online" option at checkout.
const PAYSTACK = {
  publicKey: "pk_test_2d9347b68690ab4a5b34159b35989ca510201659",
};
