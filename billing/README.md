# Rage Dictation billing

Requires Node.js 20+. No npm install is needed.

## Keys and environment

Run `node billing/keygen.mjs generate`. Embed the printed `publicKeyBase64` in the app's Ed25519 verifier. Set the corresponding private PEM in the server environment.

| Variable | Value |
| --- | --- |
| `STRIPE_SECRET_KEY` | Server-side Stripe API secret key |
| `STRIPE_WEBHOOK_SECRET` | Signing secret for this webhook endpoint |
| `LICENSE_PRIVATE_KEY` | Ed25519 private PEM with actual newlines or literal `\n` escapes |
| `RESEND_API_KEY` | Resend API key with permission to send email |
| `EMAIL_FROM` | Sender on a domain verified with Resend |
| `PORT` | Optional HTTP port, default 8787 |

For a local signing check, load `LICENSE_PRIVATE_KEY` and set `LICENSE_PUBLIC_KEY` to the generated public base64 value.

```sh
key=$(node billing/keygen.mjs sign --email user@example.com --tier personal --issued-at 2026-12-21T00:00:00Z)
node billing/keygen.mjs verify "$key"
```

Use `sign --email user@example.com --private-key-file /path/to/private.pem` to read a local PEM directly. Only this CLI option loads the Node built-in `node:fs`. Use `verify <key> --public-key <base64-or-pem>` to supply a public key explicitly.

## Stripe and Resend

1. Create a Stripe Payment Link for the Rage Dictation product and use payment methods that complete at checkout. Under **After the payment**, redirect to `https://<domain>/success?session_id={CHECKOUT_SESSION_ID}`. [Stripe Payment Link redirects](https://docs.stripe.com/payment-links/post-payment#change-confirmation-behavior)
2. Enable automatic PDF invoices for “Expense This” and optionally enable business tax ID collection. [Paid invoices](https://docs.stripe.com/receipts#automatically-send-paid-invoices), [Payment Link settings](https://docs.stripe.com/api/payment-link/create)
3. Register `https://<domain>/webhook` for `checkout.session.completed` and set `STRIPE_WEBHOOK_SECRET` to that endpoint's signing secret. The handler ignores unpaid sessions and does not subscribe to delayed payment events. [Stripe webhooks](https://docs.stripe.com/webhooks)
4. Configure the verified Resend sender and API key. [Resend Send Email API](https://resend.com/docs/api-reference/emails/send-email)

## Run and verify

```sh
node billing/server.mjs
node --test billing/keygen.test.mjs
```

Expose the server behind HTTPS and use `GET /healthz` for health checks. Treat checkout success URLs as sensitive because the session ID grants access to the license. Email retries are deduplicated in memory per process. Restarting the process or using multiple instances can result in duplicate emails.
