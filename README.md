# LLM Proxy

A lightweight local proxy for LLM APIs, supporting request routing, fallback mechanisms, and request logging.

## Architecture Overview
The LLM Proxy acts as an intermediary between OpenClaw (or any LLM client) and external LLM providers (OpenAI, Anthropic, Google, etc.). It intercepts outgoing HTTP requests, applies routing rules defined in `upstreams.json`, and forwards the requests to the designated endpoints. It also captures complete request and response payloads for debugging and observability.

## Prerequisites
- Node.js (v18 or higher recommended)
- PM2 (Recommended for background process management)

## Configuration
The proxy routing and behavior are controlled via `scripts/llm_proxy/upstreams.json`.

- Edit `scripts/llm_proxy/upstreams.json` to define your target models and fallback rules.
- The proxy reads this file to determine where to route specific model requests.

## Usage
The proxy lifecycle is managed using the provided shell scripts in the `scripts/llm_proxy/` directory:

- **Start/Enable Proxy:**
  ```bash
  ./scripts/llm_proxy/proxy-enable.sh
  ```
- **Check Status:**
  ```bash
  ./scripts/llm_proxy/proxy-status.sh
  ```
- **Stop/Disable Proxy:**
  ```bash
  ./scripts/llm_proxy/proxy-disable.sh
  ```

## Logging
The proxy logs all requests and responses in JSONL format for easy parsing and analysis.

- **Log Path:** `scripts/llm_proxy/logs/llm-proxy-YYYY-MM-DD.jsonl`
- **Format:** Each line is a complete JSON object containing timestamps, target model, request body, response status, and response body/errors.

You can tail the logs in real-time:
```bash
tail -f scripts/llm_proxy/logs/proxy.jsonl
```

## Troubleshooting
- **Proxy fails to start:** Check if the required port is already in use. Run `./scripts/llm_proxy/proxy-status.sh` or check PM2 logs (`pm2 logs llm-proxy`) for startup errors.
- **Requests are failing:** Verify that `upstreams.json` is formatted correctly and points to valid provider URLs. Ensure your API keys are valid and exported in your environment.
- **Changes to upstreams.json aren't applying:** The proxy may need a restart to pick up configuration changes, depending on implementation. Run `proxy-disable.sh` followed by `proxy-enable.sh`.
- **Logs aren't appearing:** Ensure the proxy process has write permissions to the `scripts/llm_proxy/logs/` directory.
