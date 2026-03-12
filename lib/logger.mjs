import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const logsDir = path.resolve(__dirname, '..', 'logs');

function formatDate(date = new Date()) {
  const year = String(date.getFullYear());
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  return `${year}-${month}-${day}`;
}

function parseBody(rawBody) {
  if (rawBody == null || rawBody === '') {
    return null;
  }

  try {
    return JSON.parse(rawBody);
  } catch {
    return rawBody;
  }
}

export function getLogFilePath(date = new Date()) {
  return path.join(logsDir, `llm-proxy-${formatDate(date)}.jsonl`);
}

export async function appendProxyLog(entry) {
  const logEntry = {
    timestamp: new Date().toISOString(),
    ...entry,
    requestBody: parseBody(entry.requestBody),
    responseBody: parseBody(entry.responseBody),
    responseStream: entry.responseStream ?? undefined,
  };

  // Remove undefined fields for cleaner logs
  if (logEntry.responseStream === undefined) {
    delete logEntry.responseStream;
  }

  const logPath = getLogFilePath();
  await fs.mkdir(path.dirname(logPath), { recursive: true });
  await fs.appendFile(logPath, `${JSON.stringify(logEntry)}\n`, 'utf8');
  return logPath;
}
