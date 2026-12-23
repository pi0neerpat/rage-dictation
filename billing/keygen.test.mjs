import assert from 'node:assert/strict';
import { createHmac, sign } from 'node:crypto';
import { IncomingMessage } from 'node:http';
import test from 'node:test';
import {
  base64urlDecode, base64urlEncode, generateKeypair, rawPublicKeyBase64, signLicense, verifyLicense,
} from './keygen.mjs';
import { createWebhookHandler, issueSessionLicense, verifyStripeSignature } from './webhook.mjs';
import { createSuccessHandler, renderSuccessHtml } from './success.mjs';

const keys = generateKeypair();
const payload = {
  email: 'user@example.com',
  tier: 'personal',
  issuedAt: '2026-12-21T00:00:00Z',
};
const license = signLicense({ ...payload, privateKeyPem: keys.privateKeyPem });
const [encodedPayload, encodedSignature] = license.slice(6).split('.');
const session = {
  id: 'cs_test_example',
  payment_status: 'paid',
  customer_details: { email: payload.email },
  created: Date.parse(payload.issuedAt) / 1000,
};
const secret = 'whsec_test';
const timestamp = session.created;
const stripeHeader = (body, signingSecret = secret) =>
  `t=${timestamp},v1=${createHmac('sha256', signingSecret).update(`${timestamp}.`).update(body).digest('hex')}`;

test('generates Ed25519 PEM keys and a matching 32-byte public key', () => {
  assert.match(keys.publicKeyPem, /BEGIN PUBLIC KEY/);
  assert.match(keys.privateKeyPem, /BEGIN PRIVATE KEY/);
  const raw = Buffer.from(keys.publicKeyBase64, 'base64');
  assert.equal(raw.length, 32);
  assert.equal(rawPublicKeyBase64(keys.publicKeyPem), keys.publicKeyBase64);
  assert.equal(rawPublicKeyBase64(raw), keys.publicKeyBase64);
});

test('base64url round-trips and rejects invalid or noncanonical encoding', () => {
  const bytes = Buffer.from([255, 239, 190, 10]);
  assert.equal(base64urlEncode(new Uint8Array(bytes)), '_---Cg');
  assert.deepEqual(base64urlDecode(base64urlEncode(bytes)), bytes);
  assert.deepEqual(base64urlDecode(base64urlEncode('café')), Buffer.from('café'));
  for (const value of ['Zg=', 'Z+', 'Z/', 'Zg\n', 'Z', 'Zh']) {
    assert.throws(() => base64urlDecode(value));
  }
});

test('signs canonical JSON and verifies the raw bytes with either public key form', () => {
  assert.match(license, /^RAGE1-[\w-]+\.[\w-]+$/);
  assert.equal(base64urlDecode(encodedPayload).toString(), JSON.stringify(payload));
  assert.equal(base64urlDecode(encodedSignature).length, 64);
  for (const publicKey of [keys.publicKeyPem, keys.publicKeyBase64]) {
    assert.deepEqual(verifyLicense(license, publicKey), { valid: true, payload });
    const spaced = Buffer.from(JSON.stringify(payload, null, 2));
    const signature = sign(null, spaced, keys.privateKeyPem);
    const noncanonical = `RAGE1-${base64urlEncode(spaced)}.${base64urlEncode(signature)}`;
    assert.deepEqual(verifyLicense(noncanonical, publicKey), { valid: true, payload });
  }
});

test('blocks tampered, malformed, and incorrectly signed licenses', () => {
  const changedPayload = base64urlDecode(encodedPayload);
  changedPayload[10] ^= 1;
  const changedSignature = base64urlDecode(encodedSignature);
  changedSignature[0] ^= 1;
  const signed = (body) =>
    `RAGE1-${base64urlEncode(body)}.${base64urlEncode(sign(null, Buffer.from(body), keys.privateKeyPem))}`;
  for (const key of [
    `RAGE1-${base64urlEncode(changedPayload)}.${encodedSignature}`,
    `RAGE1-${encodedPayload}.${base64urlEncode(changedSignature)}`,
    license.replace('RAGE1-', 'RAGE2-'), `RAGE1-${encodedPayload}`, license + '.more',
    license + '=', license + ' ', `RAGE1-${encodedPayload}.AA`, signed('not JSON'),
    signed('{"email":"user@example.com","tier":"personal"}'),
  ]) {
    assert.equal(verifyLicense(key, keys.publicKeyBase64).valid, false, key);
  }
  assert.equal(verifyLicense(license, generateKeypair().publicKeyBase64).valid, false);
});

test('issues a deterministic license using the Stripe session timestamp', () => {
  assert.equal(signLicense({ ...payload, privateKeyPem: keys.privateKeyPem }), license);
  assert.deepEqual(issueSessionLicense(session, keys.privateKeyPem), {
    ...payload, key: license, activationUrl: `ragedictation://activate?key=${license}`,
  });
  assert.equal(issueSessionLicense({
    ...session, customer_details: null, customer_email: payload.email,
  }, keys.privateKeyPem).key, license);
  assert.throws(() => issueSessionLicense({ ...session, created: '123' }, keys.privateKeyPem));
});

test('checks Stripe HMAC over raw bytes, rotation signatures, and freshness', () => {
  const body = Buffer.from('{"event":"test"}');
  const header = stripeHeader(body);
  const verify = (raw, value, nowSeconds = timestamp) =>
    verifyStripeSignature(raw, value, secret, { nowSeconds });
  assert.deepEqual(verify(body, header), { valid: true, timestamp });
  assert.equal(verify(body, header.replace('v1=', `v1=${'00'.repeat(32)},v1=`)).valid, true);
  for (const invalid of [undefined, '', 't=abc,v1=ab', 't=1', stripeHeader(body, 'wrong')]) {
    assert.equal(verify(body, invalid).valid, false);
  }
  assert.equal(verify(Buffer.from('changed'), header).valid, false);
  assert.equal(verify(body, header, timestamp + 301).valid, false);
  assert.equal(verify(body, header, timestamp - 301).valid, false);
});

test('escapes success page values and reserves activation href for the app scheme', () => {
  const injected = '<script>"&\'</script>';
  const escaped = '&lt;script&gt;&quot;&amp;&#39;&lt;/script&gt;';
  const html = renderSuccessHtml({
    email: injected, key: injected, activationUrl: `ragedictation://activate?key=${injected}`,
  });
  assert.equal(html.includes(injected), false);
  assert.equal(html.split(escaped).length, 4);
  assert.doesNotMatch(renderSuccessHtml({ ...payload, key: license, activationUrl: 'javascript:alert(1)' }), /href="javascript:/);
});

async function request(handler, { method = 'GET', url = '/', body, headers = {} } = {}) {
  const req = Object.assign(new IncomingMessage(null), { method, url, headers });
  if (body) req.push(Buffer.from(body));
  req.push(null);
  const fields = new Headers();
  let status;
  let result;
  await handler(req, {
    setHeader: (key, value) => fields.set(key, value),
    writeHead(code, headers) {
      status = code;
      for (const [key, value] of Object.entries(headers)) fields.set(key, value);
    },
    end: (value) => { result = value; },
  });
  assert.ok(status, 'Handler must send a response');
  return new Response(result, { status, headers: fields });
}

test('webhook retries failed emails, suppresses duplicates, and matches success page', async () => {
  let attempts = 0;
  let email;
  const webhook = createWebhookHandler({
    webhookSecret: secret, privateKeyPem: keys.privateKeyPem, nowSeconds: timestamp,
    resendApiKey: 'resend-token', emailFrom: 'license@example.com',
    fetchImpl: async (url, options) => {
      assert.equal(url, 'https://api.resend.com/emails');
      email = JSON.parse(options.body);
      attempts += 1;
      return attempts === 1 ? new Response('temporary error', { status: 503 }) : new Response('{}');
    },
  });
  const success = createSuccessHandler({
    stripeSecretKey: 'stripe-token', privateKeyPem: keys.privateKeyPem,
    fetchImpl: async (url, options) => {
      assert.equal(url, `https://api.stripe.com/v1/checkout/sessions/${session.id}`);
      assert.equal(options.headers.Authorization, 'Bearer stripe-token');
      return Response.json(session);
    },
  });
  const post = (event, signature) => {
    const body = JSON.stringify(event);
    return request(webhook, {
      method: 'POST', body, headers: { 'stripe-signature': signature ?? stripeHeader(body) },
    });
  };
  const event = { type: 'checkout.session.completed', data: { object: session } };
  assert.equal((await request(webhook)).status, 405);
  assert.equal((await request(webhook, { method: 'POST', body: 'x'.repeat(1024 * 1024 + 1) })).status, 413);
  assert.equal((await post(event, 'invalid')).status, 400);
  const unpaid = { ...session, payment_status: 'unpaid' };
  const ignored = await post({ ...event, data: { object: unpaid } });
  assert.equal((await ignored.json()).ignored, true);
  assert.equal((await post(event)).status, 502);
  const retries = await Promise.all([post(event), post(event), post(event)]);
  assert.deepEqual(retries.map((response) => response.status), [200, 200, 200]);
  assert.equal(attempts, 2);
  assert.equal(email.to, session.customer_details.email);
  assert.ok(email.text.includes(license));
  assert.ok(email.html.includes(`ragedictation://activate?key=${license}`));
  assert.equal((await request(success, { url: '/success?session_id=invalid' })).status, 400);
  const page = await request(success, { url: `/success?session_id=${session.id}` });
  assert.equal(page.status, 200);
  assert.equal(page.headers.get('cache-control'), 'no-store');
  assert.ok((await page.text()).includes(license));
});
