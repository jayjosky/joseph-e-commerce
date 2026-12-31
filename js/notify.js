// Email notifications through EmailJS. The settings are in js/config.js (EMAILJS).
// Emails are sent in the background: a failed email never stops an order or booking.

function emailEnabled() {
  return Boolean(EMAILJS.publicKey && EMAILJS.serviceId && window.emailjs);
}

function sendEmail(templateId, params) {
  if (!emailEnabled() || !templateId) return Promise.resolve(false);
  return emailjs
    .send(EMAILJS.serviceId, templateId, params, { publicKey: EMAILJS.publicKey })
    .then(() => true)
    .catch((err) => {
      console.error("Email was not sent", err);
      return false;
    });
}

// Every order and repair booking goes to the shop owner's inbox.
function notifyShopOwner(subject, text, replyTo = "") {
  return sendEmail(EMAILJS.ownerTemplateId, { subject, message: text, reply_to: replyTo });
}

// Confirmation to the customer, only when they gave an email address.
function notifyCustomer(email, subject, text) {
  if (!email) return Promise.resolve(false);
  return sendEmail(EMAILJS.customerTemplateId, { to_email: email, subject, message: text });
}
