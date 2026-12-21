import http from "node:http";
import fs from "node:fs/promises";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const ROOT_DIR = path.dirname(__filename);
const FEEDBACK_FILE = path.join(ROOT_DIR, "feedback.json");

const HOST = "127.0.0.1";
const PORT = Number(process.env.PORT || 4173);
const MAX_BODY_BYTES = 64 * 1024;
const MAX_TEXT_LENGTH = 5000;
const MAX_AUTHOR_LENGTH = 80;

const VALID_DESIGNS = new Set(["v1", "v2", "v3", "general"]);
const VALID_VOTE_DESIGNS = new Set(["v1", "v2", "v3"]);
const VALID_VIEWPORTS = new Set(["desktop", "tablet", "mobile"]);

const MIME_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".svg": "image/svg+xml; charset=utf-8",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".json": "application/json; charset=utf-8",
  ".ico": "image/x-icon",
  ".webp": "image/webp",
  ".woff2": "font/woff2",
  ".txt": "text/plain; charset=utf-8",
};

const DEFAULT_DATA = () => ({
  comments: [],
  votes: { v1: false, v2: false, v3: false },
});

let writeQueue = Promise.resolve();

function normalizeData(raw) {
  const comments = Array.isArray(raw?.comments) ? raw.comments : [];
  const votesRaw = raw?.votes && typeof raw.votes === "object" ? raw.votes : {};
  return {
    comments,
    votes: {
      v1: Boolean(votesRaw.v1),
      v2: Boolean(votesRaw.v2),
      v3: Boolean(votesRaw.v3),
    },
  };
}

async function readFeedback() {
  try {
    const content = await fs.readFile(FEEDBACK_FILE, "utf8");
    return normalizeData(JSON.parse(content));
  } catch (err) {
    if (err && err.code === "ENOENT") {
      return DEFAULT_DATA();
    }
    throw err;
  }
}

async function writeFeedbackAtomic(data) {
  const payload = JSON.stringify(normalizeData(data), null, 2) + "\n";
  const tmpFile = path.join(
    ROOT_DIR,
    `.feedback.${process.pid}.${crypto.randomBytes(6).toString("hex")}.tmp`
  );
  await fs.writeFile(tmpFile, payload, "utf8");
  try {
    await fs.rename(tmpFile, FEEDBACK_FILE);
  } catch (err) {
    await fs.unlink(tmpFile).catch(() => {});
    throw err;
  }
}

function mutateFeedback(mutator) {
  const next = writeQueue.then(async () => {
    const data = await readFeedback();
    const result = await mutator(data);
    if (result?.persist !== false) {
      await writeFeedbackAtomic(data);
    }
    return result;
  });
  writeQueue = next.catch(() => {});
  return next;
}

function sendJson(res, status, payload, extraHeaders = {}) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
    "Content-Length": Buffer.byteLength(body),
    ...extraHeaders,
  });
  res.end(body);
}

function sendError(res, status, message) {
  sendJson(res, status, { error: message });
}

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

async function readJsonBody(req) {
  const contentLength = req.headers["content-length"];
  if (contentLength && Number(contentLength) > MAX_BODY_BYTES) {
    throw new HttpError(413, `Request body exceeds ${MAX_BODY_BYTES} bytes`);
  }

  const chunks = [];
  let total = 0;

  for await (const chunk of req) {
    total += chunk.length;
    if (total > MAX_BODY_BYTES) {
      throw new HttpError(413, `Request body exceeds ${MAX_BODY_BYTES} bytes`);
    }
    chunks.push(chunk);
  }

  const raw = Buffer.concat(chunks).toString("utf8").trim();
  if (!raw) {
    throw new HttpError(400, "Request body is required");
  }

  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new HttpError(400, "Invalid JSON payload");
  }

  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new HttpError(400, "JSON body must be an object");
  }
  return parsed;
}

function validatePin(pin, design) {
  if (pin === undefined || pin === null) return null;
  if (design === "general") {
    throw new HttpError(400, "General comments cannot include a pin");
  }
  if (typeof pin !== "object" || Array.isArray(pin)) {
    throw new HttpError(400, "pin must be an object or null");
  }
  const xPct = Number(pin.xPct);
  const yPx = Number(pin.yPx);
  if (!Number.isFinite(xPct) || xPct < 0 || xPct > 100) {
    throw new HttpError(400, "pin.xPct must be a number between 0 and 100");
  }
  if (!Number.isFinite(yPx) || yPx < 0 || yPx > 100000) {
    throw new HttpError(400, "pin.yPx must be a non-negative number");
  }
  const viewportRaw =
    pin.viewport === undefined ? "desktop" : String(pin.viewport).toLowerCase();
  if (!VALID_VIEWPORTS.has(viewportRaw)) {
    throw new HttpError(
      400,
      "pin.viewport must be one of desktop, tablet, mobile"
    );
  }
  return {
    xPct: Math.round(xPct * 100) / 100,
    yPx: Math.round(yPx),
    viewport: viewportRaw,
  };
}

async function handleApi(req, res, pathname) {
  const method = req.method || "GET";

  if (pathname === "/api/comments") {
    if (method === "GET") {
      const data = await readFeedback();
      return sendJson(res, 200, data);
    }

    if (method === "POST") {
      const body = await readJsonBody(req);
      const design = body.design;
      if (typeof design !== "string" || !VALID_DESIGNS.has(design)) {
        throw new HttpError(
          400,
          'design must be one of "v1", "v2", "v3", "general"'
        );
      }

      if (typeof body.text !== "string") {
        throw new HttpError(400, "text must be a string");
      }
      const text = body.text.trim();
      if (!text) {
        throw new HttpError(400, "text cannot be empty");
      }
      if (text.length > MAX_TEXT_LENGTH) {
        throw new HttpError(
          400,
          `text exceeds maximum length of ${MAX_TEXT_LENGTH} characters`
        );
      }

      let author = "Reviewer";
      if (body.author !== undefined && body.author !== null) {
        if (typeof body.author !== "string") {
          throw new HttpError(400, "author must be a string");
        }
        const trimmedAuthor = body.author.trim();
        if (trimmedAuthor.length > MAX_AUTHOR_LENGTH) {
          throw new HttpError(
            400,
            `author exceeds maximum length of ${MAX_AUTHOR_LENGTH} characters`
          );
        }
        if (trimmedAuthor) author = trimmedAuthor;
      }

      const pin = validatePin(body.pin, design);
      const comment = {
        id: crypto.randomUUID(),
        design,
        author,
        text,
        pin,
        resolved: false,
        createdAt: new Date().toISOString(),
      };

      await mutateFeedback((data) => {
        data.comments.push(comment);
        return { persist: true };
      });

      return sendJson(res, 201, comment);
    }

    return sendError(res, 405, "Method not allowed");
  }

  const commentMatch = pathname.match(/^\/api\/comments\/([^/]+)$/);
  if (commentMatch) {
    let id;
    try {
      id = decodeURIComponent(commentMatch[1]);
    } catch {
      throw new HttpError(400, "Invalid comment id");
    }

    if (method === "PATCH") {
      const body = await readJsonBody(req);
      const hasText = Object.prototype.hasOwnProperty.call(body, "text");
      const hasResolved = Object.prototype.hasOwnProperty.call(body, "resolved");

      if (!hasText && !hasResolved) {
        throw new HttpError(
          400,
          "Provide at least one field to update: text or resolved"
        );
      }

      let nextText;
      if (hasText) {
        if (typeof body.text !== "string") {
          throw new HttpError(400, "text must be a string");
        }
        nextText = body.text.trim();
        if (!nextText) {
          throw new HttpError(400, "text cannot be empty");
        }
        if (nextText.length > MAX_TEXT_LENGTH) {
          throw new HttpError(
            400,
            `text exceeds maximum length of ${MAX_TEXT_LENGTH} characters`
          );
        }
      }

      if (hasResolved && typeof body.resolved !== "boolean") {
        throw new HttpError(400, "resolved must be a boolean");
      }

      const result = await mutateFeedback((data) => {
        const target = data.comments.find((c) => c.id === id);
        if (!target) return { persist: false, found: false };
        if (hasText) target.text = nextText;
        if (hasResolved) target.resolved = body.resolved;
        return { persist: true, found: true, comment: target };
      });

      if (!result.found) {
        return sendError(res, 404, "Comment not found");
      }
      return sendJson(res, 200, result.comment);
    }

    if (method === "DELETE") {
      const result = await mutateFeedback((data) => {
        const idx = data.comments.findIndex((c) => c.id === id);
        if (idx === -1) return { persist: false, found: false };
        data.comments.splice(idx, 1);
        return { persist: true, found: true };
      });

      if (!result.found) {
        return sendError(res, 404, "Comment not found");
      }
      return sendJson(res, 200, { deleted: true, id });
    }

    return sendError(res, 405, "Method not allowed");
  }

  if (pathname === "/api/votes") {
    if (method === "POST") {
      const body = await readJsonBody(req);
      const design = body.design;
      if (typeof design !== "string" || !VALID_VOTE_DESIGNS.has(design)) {
        throw new HttpError(400, 'design must be one of "v1", "v2", "v3"');
      }
      const hasValue = Object.prototype.hasOwnProperty.call(body, "value");
      if (hasValue && typeof body.value !== "boolean") {
        throw new HttpError(400, "value must be a boolean");
      }

      const result = await mutateFeedback((data) => {
        data.votes[design] = hasValue ? body.value : !data.votes[design];
        return { persist: true, votes: { ...data.votes } };
      });

      return sendJson(res, 200, { votes: result.votes });
    }

    return sendError(res, 405, "Method not allowed");
  }

  return sendError(res, 404, "API route not found");
}

function sendNotFoundPage(req, res, pathname) {
  const safePath = pathname
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
  const acceptsHtml = (req.headers.accept || "").includes("text/html");
  if (!acceptsHtml) {
    res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" });
    res.end(req.method === "HEAD" ? undefined : "Not Found");
    return;
  }
  const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Not Found — Rage Dictation Review</title>
  <style>
    :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif; }
    body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: Canvas; color: CanvasText; padding: 24px; }
    main { max-width: 420px; text-align: center; padding: 28px 32px; border-radius: 18px; border: 1px solid color-mix(in srgb, CanvasText 12%, transparent); background: color-mix(in srgb, CanvasText 3%, Canvas); }
    h1 { margin: 0 0 8px; font-size: 18px; font-weight: 650; letter-spacing: -0.02em; }
    p { margin: 0; font-size: 13px; line-height: 1.5; opacity: 0.68; }
    code { font-family: ui-monospace, "SF Mono", monospace; font-size: 12px; padding: 2px 6px; border-radius: 6px; background: color-mix(in srgb, CanvasText 8%, transparent); }
  </style>
</head>
<body>
  <main>
    <h1>Preview not ready yet</h1>
    <p>No file found at <code>${safePath}</code>. Once this design is generated, refresh the preview.</p>
  </main>
</body>
</html>`;
  res.writeHead(404, {
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "no-store",
    "Content-Length": Buffer.byteLength(html),
  });
  res.end(req.method === "HEAD" ? undefined : html);
}

function resolveSafeStaticPath(pathname) {
  let decoded;
  try {
    decoded = decodeURIComponent(pathname);
  } catch {
    return { error: 400 };
  }
  if (decoded.includes("\0")) {
    return { error: 400 };
  }

  const normalized = path.posix.normalize(decoded);
  const relative = normalized.replace(/^\/+/, "");
  const resolved = path.resolve(ROOT_DIR, relative);

  if (resolved !== ROOT_DIR && !resolved.startsWith(ROOT_DIR + path.sep)) {
    return { error: 403 };
  }

  const base = path.basename(resolved);
  if (
    resolved === FEEDBACK_FILE ||
    base === "server.mjs" ||
    base.startsWith(".")
  ) {
    return { error: 404 };
  }

  return { resolved, pathname: normalized };
}

async function handleStatic(req, res, url) {
  const method = req.method || "GET";
  if (method !== "GET" && method !== "HEAD") {
    res.writeHead(405, { "Content-Type": "text/plain; charset=utf-8" });
    res.end("Method Not Allowed");
    return;
  }

  const check = resolveSafeStaticPath(url.pathname);
  if (check.error) {
    res.writeHead(check.error, { "Content-Type": "text/plain; charset=utf-8" });
    res.end(check.error === 404 ? "Not Found" : "Forbidden");
    return;
  }

  let filePath = check.resolved;
  let stat;
  try {
    stat = await fs.stat(filePath);
  } catch (err) {
    if (err && (err.code === "ENOENT" || err.code === "ENOTDIR")) {
      return sendNotFoundPage(req, res, url.pathname);
    }
    throw err;
  }

  if (stat.isDirectory()) {
    if (!url.pathname.endsWith("/")) {
      res.writeHead(302, {
        Location: `${url.pathname}/${url.search}`,
        "Cache-Control": "no-store",
      });
      res.end();
      return;
    }
    filePath = path.join(filePath, "index.html");
    try {
      stat = await fs.stat(filePath);
    } catch (err) {
      if (err && err.code === "ENOENT") {
        return sendNotFoundPage(req, res, url.pathname);
      }
      throw err;
    }
    if (!stat.isFile()) {
      return sendNotFoundPage(req, res, url.pathname);
    }
  } else if (!stat.isFile()) {
    return sendNotFoundPage(req, res, url.pathname);
  }

  const ext = path.extname(filePath).toLowerCase();
  const contentType = MIME_TYPES[ext] || "application/octet-stream";
  const isCodeOrHtml =
    ext === ".html" || ext === ".css" || ext === ".js" || ext === ".mjs";

  const headers = {
    "Content-Type": contentType,
    "Content-Length": stat.size,
    "Cache-Control": isCodeOrHtml ? "no-cache" : "public, max-age=300",
    "X-Content-Type-Options": "nosniff",
  };

  res.writeHead(200, headers);
  if (method === "HEAD") {
    res.end();
    return;
  }

  const data = await fs.readFile(filePath);
  res.end(data);
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${req.headers.host || `${HOST}:${PORT}`}`);
    if (url.pathname.startsWith("/api/")) {
      await handleApi(req, res, url.pathname);
      return;
    }
    await handleStatic(req, res, url);
  } catch (err) {
    if (err instanceof HttpError) {
      return sendError(res, err.status, err.message);
    }
    console.error("Server error:", err);
    if (!res.headersSent) {
      sendError(res, 500, "Internal server error");
    } else {
      res.end();
    }
  }
});

server.listen(PORT, HOST, () => {
  console.log(`Rage Dictation Design Review Studio running at http://${HOST}:${PORT}`);
  console.log(`Feedback persisted to ${FEEDBACK_FILE}`);
});

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.on(signal, () => {
    server.close(() => process.exit(0));
  });
}
