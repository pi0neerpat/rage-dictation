import { createPrivateKey, createPublicKey, generateKeyPairSync, KeyObject, sign, verify } from 'node:crypto';
import { pathToFileURL } from 'node:url';

const prefix = 'RAGE1-';
const ed25519Spki = Buffer.from('302a300506032b6570032100', 'hex');

export function base64urlEncode(input) {
  return Buffer.from(input).toString('base64url');
}

export function base64urlDecode(value) {
  if (typeof value !== 'string' || /[^A-Za-z0-9_-]/.test(value) || value.length % 4 === 1) {
    throw new Error('Invalid base64url encoding');
  }
  const bytes = Buffer.from(value, 'base64url');
  if (base64urlEncode(bytes) !== value) throw new Error('Noncanonical base64url encoding');
  return bytes;
}

function ed25519PublicKey(publicKey) {
  const key = publicKey instanceof KeyObject && publicKey.type === 'public'
    ? publicKey : createPublicKey(publicKey);
  if (key.asymmetricKeyType !== 'ed25519') throw new Error('Expected an Ed25519 public key');
  return key;
}

export function rawPublicKeyBase64(publicKey) {
  const raw = Buffer.isBuffer(publicKey) ? publicKey
    : ed25519PublicKey(publicKey).export({ type: 'spki', format: 'der' }).subarray(ed25519Spki.length);
  if (raw.length !== 32) throw new Error('Expected a 32-byte Ed25519 public key');
  return raw.toString('base64');
}

export function generateKeypair() {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  return {
    publicKeyPem: publicKey.export({ type: 'spki', format: 'pem' }),
    privateKeyPem: privateKey.export({ type: 'pkcs8', format: 'pem' }),
    publicKeyBase64: rawPublicKeyBase64(publicKey),
  };
}

export function signLicense({
  email, tier = 'personal', issuedAt = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z'), privateKeyPem,
}) {
  if (typeof email !== 'string' || !email.trim()) throw new Error('Email is required');
  if (typeof tier !== 'string' || typeof issuedAt !== 'string') throw new Error('Invalid license fields');
  const privateKey = createPrivateKey(privateKeyPem);
  if (privateKey.asymmetricKeyType !== 'ed25519') throw new Error('Expected an Ed25519 private key');
  const bytes = Buffer.from(JSON.stringify({ email, tier, issuedAt }), 'utf8');
  return `${prefix}${base64urlEncode(bytes)}.${base64urlEncode(sign(null, bytes, privateKey))}`;
}

export function verifyLicense(key, publicKey) {
  try {
    if (typeof key !== 'string' || !key.startsWith(prefix)) throw new Error('Invalid license prefix');
    const segments = key.slice(prefix.length).split('.');
    if (segments.length !== 2 || !segments[0] || !segments[1]) throw new Error('Invalid license format');
    const bytes = base64urlDecode(segments[0]);
    const signature = base64urlDecode(segments[1]);
    if (signature.length !== 64) throw new Error('Invalid Ed25519 signature length');

    let verificationKey = publicKey;
    if (typeof publicKey === 'string' && !publicKey.includes('-----BEGIN ')) {
      const raw = Buffer.from(publicKey, 'base64');
      if (raw.toString('base64') !== publicKey) throw new Error('Invalid public key base64');
      verificationKey = raw;
    }
    if (Buffer.isBuffer(verificationKey)) {
      if (verificationKey.length !== 32) throw new Error('Expected a 32-byte Ed25519 public key');
      verificationKey = {
        key: Buffer.concat([ed25519Spki, verificationKey]), type: 'spki', format: 'der',
      };
    }
    if (!verify(null, bytes, ed25519PublicKey(verificationKey), signature)) {
      throw new Error('Invalid license signature');
    }

    const payload = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    if (typeof payload?.email !== 'string' || typeof payload.tier !== 'string'
      || typeof payload.issuedAt !== 'string') {
      throw new Error('Invalid license payload');
    }
    return { valid: true, payload };
  } catch (error) {
    return { valid: false, error: error.message };
  }
}

function readOptions(args, allowed) {
  const options = {};
  for (let index = 0; index < args.length; index += 2) {
    const name = args[index];
    const value = args[index + 1];
    if (!allowed.includes(name) || !value || value.startsWith('--')) {
      throw new Error(`Invalid or missing value for ${name}`);
    }
    options[name] = value;
  }
  return options;
}

async function runCli([command, ...args]) {
  if (command === 'generate' && args.length === 0) {
    const { publicKeyBase64, publicKeyPem, privateKeyPem } = generateKeypair();
    console.log(`publicKeyBase64\n${publicKeyBase64}\n\npublicKeyPem\n${publicKeyPem}\nprivateKeyPem\n${privateKeyPem}`);
    return;
  }

  if (command === 'sign') {
    const options = readOptions(args, ['--email', '--tier', '--issued-at', '--private-key-file']);
    let privateKeyPem = process.env.LICENSE_PRIVATE_KEY?.replace(/\\n/g, '\n');
    if (options['--private-key-file']) {
      const { readFileSync } = await import('node:fs');
      privateKeyPem = readFileSync(options['--private-key-file'], 'utf8');
    }
    if (!privateKeyPem) throw new Error('Set LICENSE_PRIVATE_KEY or use --private-key-file');
    console.log(signLicense({
      email: options['--email'], tier: options['--tier'], issuedAt: options['--issued-at'], privateKeyPem,
    }));
    return;
  }

  if (command === 'verify') {
    const [key, ...flags] = args;
    const options = readOptions(flags, ['--public-key']);
    const publicKey = options['--public-key'] ?? process.env.LICENSE_PUBLIC_KEY;
    if (!publicKey) throw new Error('Set LICENSE_PUBLIC_KEY or use --public-key');
    const result = verifyLicense(key, publicKey.replace(/\\n/g, '\n'));
    if (!result.valid) throw new Error(result.error);
    console.log(JSON.stringify(result.payload));
    return;
  }

  throw new Error('Usage: node billing/keygen.mjs generate | sign --email <email> | verify <key>');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    await runCli(process.argv.slice(2));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
