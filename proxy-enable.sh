#!/bin/bash
# proxy-enable.sh - Enable the LLM proxy for debugging
#
# This script:
# 1. Starts the proxy via PM2 (or nohup fallback)
# 2. Backs up current provider base URLs from OpenClaw config
# 3. Rewrites provider base URLs to point at the proxy
# 4. Saves state to config/state.json

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$SCRIPT_DIR/config"
SERVER_SCRIPT="$SCRIPT_DIR/server.mjs"
STATE_FILE="$CONFIG_DIR/state.json"
OPENCLAW_CONFIG="$HOME/.openclaw/openclaw.json"
PROXY_HOST="127.0.0.1"
PROXY_PORT="${LLM_PROXY_PORT:-4318}"
PROXY_BASE_URL="http://$PROXY_HOST:$PROXY_PORT"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Check if proxy is already running
is_proxy_running() {
    if command -v pm2 &> /dev/null; then
        pm2 describe llm-proxy &> /dev/null
    else
        pgrep -f "node.*server.mjs" > /dev/null 2>&1
    fi
}

# Start the proxy server
start_proxy() {
    if is_proxy_running; then
        log_warn "Proxy is already running"
        return 0
    fi

    log_info "Starting LLM proxy on $PROXY_BASE_URL..."

    if command -v pm2 &> /dev/null; then
        pm2 start "$SERVER_SCRIPT" --name llm-proxy -- \
            --cwd "$SCRIPT_DIR" > /dev/null 2>&1
        log_info "Started via PM2"
    else
        # Fallback to nohup
        nohup node "$SERVER_SCRIPT" > "$SCRIPT_DIR/logs/proxy.log" 2>&1 &
        echo $! > "$SCRIPT_DIR/logs/proxy.pid"
        log_info "Started via nohup (PID: $(cat "$SCRIPT_DIR/logs/proxy.pid"))"
    fi

    # Wait for proxy to be ready
    local max_attempts=10
    local attempt=1
    while [ $attempt -le $max_attempts ]; do
        if curl -s "http://$PROXY_HOST:$PROXY_PORT/health" > /dev/null 2>&1; then
            log_info "Proxy is healthy and ready"
            return 0
        fi
        sleep 0.5
        attempt=$((attempt + 1))
    done

    log_error "Proxy failed to start within timeout"
    return 1
}

# Backup current OpenClaw provider URLs
backup_providers() {
    log_info "Backing up current provider base URLs..."

    # Read current providers from OpenClaw config
    if [ ! -f "$OPENCLAW_CONFIG" ]; then
        log_error "OpenClaw config not found at $OPENCLAW_CONFIG"
        return 1
    fi

    # Create backup using node to parse JSON (macOS/BSD compatible)
    node -e "
        const fs = require('fs');
        const config = JSON.parse(fs.readFileSync('$OPENCLAW_CONFIG', 'utf8'));
        const providers = config.models?.providers || {};
        const backup = {};
        for (const [name, cfg] of Object.entries(providers)) {
            if (cfg.baseUrl) {
                backup[name] = { baseUrl: cfg.baseUrl };
            }
        }
        console.log(JSON.stringify(backup, null, 2));
    " > "$CONFIG_DIR/providers.backup.json"

    log_info "Backup saved to $CONFIG_DIR/providers.backup.json"
}

# Redirect OpenClaw providers to proxy
redirect_providers() {
    log_info "Redirecting provider base URLs to proxy..."

    # Get list of providers from upstreams config
    if [ ! -f "$CONFIG_DIR/upstreams.json" ]; then
        log_error "Upstreams config not found at $CONFIG_DIR/upstreams.json"
        return 1
    fi

    # Update OpenClaw config to point providers to proxy
    node -e "
        const fs = require('fs');
        const upstreams = JSON.parse(fs.readFileSync('$CONFIG_DIR/upstreams.json', 'utf8'));
        const config = JSON.parse(fs.readFileSync('$OPENCLAW_CONFIG', 'utf8'));
        
        if (!config.models) config.models = {};
        if (!config.models.providers) config.models.providers = {};

        for (const provider of Object.keys(upstreams)) {
            if (config.models.providers[provider]) {
                config.models.providers[provider].baseUrl = '$PROXY_BASE_URL/' + provider;
            }
        }

        fs.writeFileSync('$OPENCLAW_CONFIG', JSON.stringify(config, null, 2));
        console.log('Updated providers:', Object.keys(upstreams).join(', '));
    "

    log_info "Provider base URLs redirected to proxy"
}

# Save runtime state
save_state() {
    log_info "Saving runtime state..."

    node -e "
        const fs = require('fs');
        const backup = JSON.parse(fs.readFileSync('$CONFIG_DIR/providers.backup.json', 'utf8'));
        
        const state = {
            enabled: true,
            enabledAt: new Date().toISOString(),
            proxy: {
                host: '$PROXY_HOST',
                port: $PROXY_PORT,
                baseUrl: '$PROXY_BASE_URL'
            },
            backupProviders: backup,
            openclawConfig: '$OPENCLAW_CONFIG'
        };

        fs.writeFileSync('$STATE_FILE', JSON.stringify(state, null, 2));
    "

    log_info "State saved to $STATE_FILE"
}

# Main
main() {
    log_info "Enabling LLM proxy..."
    echo ""

    # Check if already enabled
    if [ -f "$STATE_FILE" ]; then
        local current_enabled=$(node -e "
            const state = require('$STATE_FILE');
            console.log(state.enabled ? 'true' : 'false');
        " 2>/dev/null || echo "false")

        if [ "$current_enabled" = "true" ]; then
            log_warn "Proxy is already enabled. Run proxy-disable.sh first to re-enable."
            exit 0
        fi
    fi

    # Create config directory if needed
    mkdir -p "$CONFIG_DIR"
    mkdir -p "$SCRIPT_DIR/logs"

    # Execute steps
    start_proxy || exit 1
    backup_providers || exit 1
    redirect_providers || exit 1
    save_state || exit 1

    echo ""
    log_info "LLM proxy enabled successfully!"
    log_info "Proxy URL: $PROXY_BASE_URL"
    log_info "Run 'proxy-status.sh' to check status"
    log_info "Run 'proxy-disable.sh' to restore original URLs"
}

main "$@"
