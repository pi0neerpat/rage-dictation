import { createHmac, timingSafeEqual } from 'node:crypto';
import { signLicense } from './keygen.mjs';

export function verifyStripeSignature(rawBody, signatureHeader, webhookSecret, {
  toleranceSeconds = 300, nowSeconds = Math.floor(Date.now() / 1000),
} = {}) {
  if (typeof signatureHeader !== 'string') {
    return { valid: false, error: 'Missing Stripe signature' };
  }

  const fields = signatureHeader.split(',').map((field) => field.trim());
  const timestamps = fields.filter((field) => field.startsWith('t='));
  const timestampText = timestamps[0]?.slice(2);
  const timestamp = Number(timestampText);
  if (timestamps.length !== 1 || !/^\d+$/.test(timestampText) || !Number.isSafeInteger(timestamp)) {
    return { valid: false, error: 'Invalid Stripe signature timestamp' };
  }
  if (Math.abs(nowSeconds - timestamp) > toleranceSeconds) {
    return { valid: false, error: 'Stripe signature timestamp is outside tolerance' };
  }

  const expected = createHmac('sha256', webhookSecret).update(`${timestampText}.`).update(rawBody).digest();
  for (const field of fields) {
    if (!/^v1=[a-f0-9]{64}$/i.test(field)) continue;
    const candidate = Buffer.from(field.slice(3), 'hex');
    if (candidate.length === expected.length && timingSafeEqual(candidate, expected)) {
      return { valid: true, timestamp };
    }
  }
  return { valid: false, error: 'Invalid Stripe signature' };
}

export function issueSessionLicense(session, privateKeyPem) {
  const email = session.customer_details?.email || session.customer_email;
  if (!Number.isFinite(session.created)) throw new Error('Invalid Checkout Session creation time');
  const issuedAt = new Date(session.created * 1000).toISOString().replace('.000Z', 'Z');
  const tier = session.metadata?.tier || 'personal';
  const key = signLicense({ email, tier, issuedAt, privateKeyPem });
  return { email, tier, issuedAt, key, activationUrl: `ragedictation://activate?key=${key}` };
}

export function escapeHtml(value) {
  const escaped = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
  return String(value).replace(/[&<>"']/g, (character) => escaped[character]);
}

export async function sendLicenseEmail({ apiKey, from, to, key, activationUrl, fetchImpl = fetch }) {
  const response = await fetchImpl('https://api.resend.com/emails', {
    method: 'POST',
    headers: { Authorization: `Bearer ${apiKey}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      from,
      to,
      subject: 'Your Rage Dictation license',
      text: `Activate Rage Dictation: ${activationUrl}\n\nOr paste this license key into the app:\n${key}`,
      html: `<p><a href="${escapeHtml(activationUrl)}">Activate Rage Dictation</a></p>
<p>Or paste this license key into the app:</p><p><code>${escapeHtml(key)}</code></p>`,
    }),
  });
  if (!response.ok) {
    const detail = await response.text();
    throw new Error(`Resend returned HTTP ${response.status}: ${detail.slice(0, 200)}`);
  }
}

export function createWebhookHandler({
  webhookSecret, privateKeyPem, resendApiKey, emailFrom,
  // shortcut: in-memory Set only suppresses duplicates per process; multi-instance deployments should swap in persistent storage.
  processedSessions = new Set(), fetchImpl = fetch, toleranceSeconds = 300, nowSeconds,
} = {}) {
  const inFlight = new Map();
  return async (req, res) => {
    const respond = (status, body) => {
      res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify(body));
    };
    if (req.method !== 'POST') {
      res.setHeader('Allow', 'POST');
      return respond(405, { error: 'Method not allowed' });
    }

    const chunks = [];
    let size = 0;
    try {
      for await (const chunk of req.iterator({ destroyOnReturn: false })) {
        size += chunk.length;
        if (size > 1024 * 1024) {
          res.setHeader('Connection', 'close');
          return respond(413, { error: 'Request body exceeds 1 MiB' });
        }
        chunks.push(chunk);
      }
    } catch {
      return respond(400, { error: 'Could not read request body' });
    }

    const rawBody = Buffer.concat(chunks, size);
    const signature = verifyStripeSignature(rawBody, req.headers['stripe-signature'], webhookSecret, {
      toleranceSeconds, nowSeconds,
    });
    if (!signature.valid) return respond(400, { error: signature.error });

    let event;
    try {
      event = JSON.parse(rawBody.toString('utf8'));
    } catch {
      return respond(400, { error: 'Invalid JSON' });
    }
    if (!event || typeof event.type !== 'string') return respond(400, { error: 'Invalid Stripe event' });
    if (event.type !== 'checkout.session.completed') return respond(200, { received: true, ignored: true });

    const session = event.data?.object;
    const sessionId = session?.id;
    if (typeof sessionId !== 'string' || !sessionId.trim()) {
      return respond(400, { error: 'Missing Checkout Session ID' });
    }
    if (session.payment_status !== 'paid') return respond(200, { received: true, ignored: true });
    if (processedSessions.has(sessionId)) return respond(200, { received: true, sessionId });

    let attempt = inFlight.get(sessionId);
    if (!attempt) {
      let license;
      try {
        license = issueSessionLicense(session, privateKeyPem);
      } catch {
        return respond(400, { error: 'Could not issue a license for this Checkout Session' });
      }
      attempt = sendLicenseEmail({
        apiKey: resendApiKey, from: emailFrom, to: license.email,
        key: license.key, activationUrl: license.activationUrl, fetchImpl,
      }).then(() => processedSessions.add(sessionId)).finally(() => inFlight.delete(sessionId));
      inFlight.set(sessionId, attempt);
    }
    try {
      await attempt;
      return respond(200, { received: true, sessionId });
    } catch {
      return respond(502, { error: 'Could not send license email' });
    }
  };
}
