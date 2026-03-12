import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { appendProxyLog } from './lib/logger.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const configPath = process.env.LLM_PROXY_CONFIG ?? path.join(__dirname, 'config', 'upstreams.json');
const host = '127.0.0.1';
const port = Number.parseInt(process.env.LLM_PROXY_PORT ?? '4318', 10);
const upstreams = loadUpstreams(configPath);

function loadUpstreams(filePath) {
  const raw = fs.readFileSync(filePath, 'utf8');
  const parsed = JSON.parse(raw);

  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new Error(`invalid upstream config at ${filePath}`);
  }

  return parsed;
}

function createRequestId() {
  return crypto.randomUUID();
}

function sendJson(res, statusCode, body) {
  const payload = JSON.stringify(body);
  res.writeHead(statusCode, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
  });
  res.end(payload);
}

function resolveUpstreamTarget(reqUrl) {
  const requestUrl = new URL(reqUrl, `http://${host}:${port}`);
  const segments = requestUrl.pathname.split('/').filter(Boolean);
  const providerKey = segments.shift();

  if (!providerKey) {
    return { error: 'missing provider path segment' };
  }

  const upstream = upstreams[providerKey];
  if (!upstream) {
    return { error: `unknown provider: ${providerKey}` };
  }

  const upstreamUrl = new URL(upstream.upstreamBaseUrl);
  const upstreamPath = `/${segments.join('/')}`;
  upstreamUrl.pathname = `${upstreamUrl.pathname.replace(/\/$/, '')}${upstreamPath}`;
  upstreamUrl.search = requestUrl.search;

  return { providerKey, upstream, upstreamUrl };
}

function collectRequestBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];

    req.on('data', (chunk) => {
      chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
    });
    req.on('end', () => {
      resolve(Buffer.concat(chunks));
    });
    req.on('error', reject);
  });
}

function isStreamingResponse(headers) {
  const contentType = headers['content-type'] || '';
  const transferEncoding = headers['transfer-encoding'] || '';
  
  return (
    contentType.toLowerCase().includes('text/event-stream') ||
    transferEncoding.toLowerCase().includes('chunked')
  );
}

function createBufferedResponseHeaders(headers, requestId, responseBuffer) {
  const responseHeaders = { ...headers };

  for (const headerName of [
    'connection',
    'keep-alive',
    'proxy-authenticate',
    'proxy-authorization',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
  ]) {
    delete responseHeaders[headerName];
  }

  responseHeaders['x-request-id'] = requestId;
  responseHeaders['content-length'] = Buffer.byteLength(responseBuffer);

  return responseHeaders;
}

function createStreamingResponseHeaders(headers, requestId) {
  const responseHeaders = { ...headers };

  for (const headerName of [
    'connection',
    'keep-alive',
    'proxy-authenticate',
    'proxy-authorization',
    'te',
    'trailer',
    'upgrade',
  ]) {
    delete responseHeaders[headerName];
  }

  responseHeaders['x-request-id'] = requestId;

  return responseHeaders;
}

const server = http.createServer(async (req, res) => {
  const requestId = createRequestId();
  res.setHeader('x-request-id', requestId);

  if (!req.url) {
    sendJson(res, 400, { error: 'missing request url', requestId });
    return;
  }

  if (req.url === '/health') {
    sendJson(res, 200, {
      ok: true,
      host,
      port,
      upstreamCount: Object.keys(upstreams).length,
      requestId,
    });
    return;
  }

  const target = resolveUpstreamTarget(req.url);
  if (target.error) {
    sendJson(res, 404, { error: target.error, requestId });
    return;
  }

  const { providerKey, upstreamUrl } = target;
  const transport = upstreamUrl.protocol === 'https:' ? https : http;
  const headers = { ...req.headers, host: upstreamUrl.host, 'x-request-id': requestId };

  let requestBuffer;
  try {
    requestBuffer = await collectRequestBody(req);
  } catch (error) {
    sendJson(res, 400, {
      error: 'failed to read request body',
      message: error.message,
      requestId,
    });
    return;
  }

  const upstreamReq = transport.request(upstreamUrl, {
    method: req.method,
    headers,
  });

  upstreamReq.on('error', (error) => {
    if (res.headersSent) {
      res.destroy(error);
      return;
    }

    sendJson(res, 502, {
      error: 'upstream request failed',
      message: error.message,
      requestId,
    });
  });

  upstreamReq.end(requestBuffer);

  upstreamReq.on('response', async (upstreamRes) => {
    const statusCode = upstreamRes.statusCode ?? 502;
    const upstreamHeaders = upstreamRes.headers;

    if (isStreamingResponse(upstreamHeaders)) {
      const responseHeaders = createStreamingResponseHeaders(upstreamHeaders, requestId);
      res.writeHead(statusCode, responseHeaders);

      let chunkCount = 0;
      let byteCount = 0;
      const contentType = upstreamHeaders['content-type'] || 'application/octet-stream';

      upstreamRes.on('data', (chunk) => {
        chunkCount += 1;
        byteCount += Buffer.isBuffer(chunk) ? chunk.length : Buffer.byteLength(chunk);
        res.write(chunk);
      });

      upstreamRes.on('end', async () => {
        res.end();

        try {
          await appendProxyLog({
            requestId,
            provider: providerKey,
            method: req.method,
            path: new URL(req.url, `http://${host}:${port}`).pathname,
            statusCode,
            requestBody: requestBuffer.toString('utf8'),
            responseBody: null,
            responseStream: {
              chunkCount,
              byteCount,
              completed: true,
              contentType,
            },
          });
        } catch (error) {
          console.error(`failed to write proxy log: ${error.message}`);
        }
      });

      upstreamRes.on('error', (error) => {
        res.destroy(error);
      });
    } else {
      const responseChunks = [];

      upstreamRes.on('data', (chunk) => {
        responseChunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
      });

      upstreamRes.on('end', async () => {
        const responseBuffer = Buffer.concat(responseChunks);
        const responseHeaders = createBufferedResponseHeaders(
          upstreamHeaders,
          requestId,
          responseBuffer,
        );

        res.writeHead(statusCode, responseHeaders);
        res.end(responseBuffer);

        try {
          await appendProxyLog({
            requestId,
            provider: providerKey,
            method: req.method,
            path: new URL(req.url, `http://${host}:${port}`).pathname,
            statusCode,
            requestBody: requestBuffer.toString('utf8'),
            responseBody: responseBuffer.toString('utf8'),
          });
        } catch (error) {
          console.error(`failed to write proxy log: ${error.message}`);
        }
      });

      upstreamRes.on('error', (error) => {
        if (!res.headersSent) {
          sendJson(res, 502, {
            error: 'upstream response failed',
            message: error.message,
            requestId,
          });
          return;
        }

        res.destroy(error);
      });
    }
  });
});

server.on('clientError', (error, socket) => {
  socket.end('HTTP/1.1 400 Bad Request\r\n\r\n');
  console.error(`client error: ${error.message}`);
});

server.listen(port, host, () => {
  console.log(`llm proxy listening on http://${host}:${port}`);
});

for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    server.close(() => {
      process.exit(0);
    });
  });
}
