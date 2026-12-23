import { createHash } from 'node:crypto';
import { escapeHtml, issueSessionLicense } from './webhook.mjs';

export { escapeHtml };

const copyScript = `
document.getElementById('copy').addEventListener('click', async () => {
  const key = document.getElementById('license');
  const status = document.getElementById('copy-status');
  try {
    await navigator.clipboard.writeText(key.value);
    status.textContent = 'License key copied.';
  } catch {
    key.focus();
    key.select();
    status.textContent = document.execCommand('copy') ? 'License key copied.' : 'Press Ctrl+C or Command+C to copy.';
  }
});
`;
const copyScriptHash = createHash('sha256').update(copyScript).digest('base64');

function page(title, body, script = '') {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-${copyScriptHash}'; base-uri 'none'; form-action 'none'">
<title>${title} · Rage Dictation</title>
<style>
:root {
  color-scheme: dark;
  --base: #10110e;
  --ink: #f5f6ed;
  --soft: #bdc0b1;
  --muted: #a3a794;
  --line: #32352a;
  --lime: #c7f542;
  --mono: "SF Mono", ui-monospace, Menlo, Consolas, monospace;
}
* { box-sizing: border-box; }
body { background: var(--base); color: var(--ink); font: 1rem/1.6 system-ui, sans-serif; margin: 0; padding: 2rem 1rem; }
main { max-width: 42rem; margin: 6vh auto; padding: clamp(1rem, 5vw, 2.5rem); border: 1px solid var(--line); border-radius: 1rem; }
h1 { line-height: 1.15; }
p { color: var(--soft); overflow-wrap: anywhere; }
label { display: block; margin-bottom: .4rem; }
textarea { display: block; width: 100%; min-height: 8em; resize: vertical; overflow-wrap: anywhere; background: var(--base); color: var(--ink); border: 1px solid var(--line); border-radius: .5rem; padding: .8rem; font: .875rem/1.5 var(--mono); }
.actions { display: flex; flex-wrap: wrap; gap: .75rem; margin-top: 1rem; }
button, a { border-radius: .5rem; border: 1px solid var(--line); padding: .65rem .9rem; font: inherit; cursor: pointer; }
button { background: var(--base); color: var(--ink); }
a { background: var(--lime); color: var(--base); text-decoration: none; font-weight: 650; }
:focus-visible { outline: 2px solid var(--lime); outline-offset: 3px; }
#copy-status { color: var(--muted); margin-bottom: 0; }
</style>
</head>
<body><main>${body}</main>${script}</body>
</html>`;
}

export function renderSuccessHtml({ email, key, activationUrl }) {
  const activate = activationUrl.startsWith('ragedictation://activate?key=')
    ? `<a href="${escapeHtml(activationUrl)}">1-Click Activate in Rage Dictation</a>`
    : '';
  return page('Your license is ready', `<h1>Your license is ready</h1>
<p>License for <strong>${escapeHtml(email)}</strong>. Activate below or paste the key into Rage Dictation.</p>
<label for="license">License key</label>
<textarea id="license" readonly spellcheck="false">${escapeHtml(key)}</textarea>
<div class="actions">${activate}<button type="button" id="copy">Copy License Key</button></div>
<p id="copy-status" role="status"></p>`, `<script>${copyScript}</script>`);
}

export function createSuccessHandler({ stripeSecretKey, privateKeyPem, fetchImpl = fetch } = {}) {
  return async (req, res) => {
    const respond = (status, html) => {
      res.writeHead(status, {
        'Content-Type': 'text/html; charset=utf-8',
        'Cache-Control': 'no-store',
        'Referrer-Policy': 'no-referrer',
        'X-Frame-Options': 'DENY',
      });
      res.end(html);
    };
    const error = (status, message) =>
      respond(status, page('Checkout status', `<h1>Checkout status</h1><p>${message}</p>`));

    if (req.method !== 'GET') {
      res.setHeader('Allow', 'GET');
      return error(405, 'Open the checkout success link in your browser.');
    }
    const sessionId = new URL(req.url, 'http://localhost').searchParams.get('session_id');
    if (!sessionId || !/^cs_[a-zA-Z0-9_]+$/.test(sessionId) || /\s/.test(sessionId)) {
      return error(400, 'The Checkout Session ID is missing or invalid.');
    }

    let session;
    try {
      const response = await fetchImpl(
        `https://api.stripe.com/v1/checkout/sessions/${encodeURIComponent(sessionId)}`,
        { headers: { Authorization: `Bearer ${stripeSecretKey}` } },
      );
      if (response.status === 404) return error(404, 'This Checkout Session could not be found.');
      if (!response.ok) return error(502, 'Stripe could not confirm your checkout. Please try again.');
      session = await response.json();
      if (session?.id !== sessionId) return error(502, 'Stripe returned an unexpected Checkout Session.');
      if (session.payment_status !== 'paid') {
        return error(402, 'Your payment has not completed. Please check your payment status.');
      }
      return respond(200, renderSuccessHtml(issueSessionLicense(session, privateKeyPem)));
    } catch {
      return error(502, 'Your license is temporarily unavailable. Please try again.');
    }
  };
}
