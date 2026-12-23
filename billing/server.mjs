import { createServer } from 'node:http';
import { pathToFileURL } from 'node:url';
import { createSuccessHandler } from './success.mjs';
import { createWebhookHandler } from './webhook.mjs';

function start() {
  const required = [
    'STRIPE_SECRET_KEY', 'STRIPE_WEBHOOK_SECRET', 'LICENSE_PRIVATE_KEY', 'RESEND_API_KEY', 'EMAIL_FROM',
  ];
  const missing = required.filter((name) => !process.env[name]?.trim());
  if (missing.length) throw new Error(`Missing required environment variables: ${missing.join(', ')}`);

  const port = Number(process.env.PORT ?? 8787);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('PORT must be a valid TCP port');
  const privateKeyPem = process.env.LICENSE_PRIVATE_KEY.replace(/\\n/g, '\n');
  const webhook = createWebhookHandler({
    privateKeyPem,
    webhookSecret: process.env.STRIPE_WEBHOOK_SECRET,
    resendApiKey: process.env.RESEND_API_KEY,
    emailFrom: process.env.EMAIL_FROM,
  });
  const success = createSuccessHandler({ privateKeyPem, stripeSecretKey: process.env.STRIPE_SECRET_KEY });

  createServer((req, res) => {
    const path = req.url.split('?')[0];
    if (path === '/webhook') return webhook(req, res);
    if (path === '/success') return success(req, res);
    const healthy = path === '/healthz' && req.method === 'GET';
    res.writeHead(healthy ? 200 : 404, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(healthy ? '{"ok":true}' : '{"error":"Not found"}');
  }).listen(port, () => console.log(`Billing server listening on port ${port}`));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    start();
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
