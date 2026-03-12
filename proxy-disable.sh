#!/bin/bash
# proxy-disable.sh - Disable the LLM proxy and restore original URLs
#
# This script:
# 1. Restores provider base URLs from the backup in state.json
# 2. Stops the proxy process

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$SCRIPT_DIR/config"
STATE_FILE="$CONFIG_DIR/state.json"
OPENCLAW_CONFIG="$HOME/.openclaw/openclaw.json"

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

# Check if proxy is running
is_proxy_running() {
    if command -v pm2 &> /dev/null; then
        pm2 describe llm-proxy &> /dev/null
    else
        pgrep -f "node.*server.mjs" > /dev/null 2>&1
    fi
}

# Stop the proxy server
stop_proxy() {
    log_info "Stopping LLM proxy..."

    if command -v pm2 &> /dev/null; then
        if pm2 describe llm-proxy &> /dev/null; then
            pm2 stop llm-proxy > /dev/null 2>&1
            pm2 delete llm-proxy > /dev/null 2>&1
            log_info "Stopped via PM2"
        else
            log_warn "No PM2 process found for llm-proxy"
        fi
    else
        # Fallback: kill via PID file or process match
        if [ -f "$SCRIPT_DIR/logs/proxy.pid" ]; then
            local pid=$(cat "$SCRIPT_DIR/logs/proxy.pid")
            if kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null || true
                log_info "Stopped nohup process (PID: $pid)"
            fi
            rm -f "$SCRIPT_DIR/logs/proxy.pid"
        else
            # Try to find and kill by process name
            local pids=$(pgrep -f "node.*server.mjs" 2>/dev/null || true)
            if [ -n "$pids" ]; then
                echo "$pids" | xargs kill 2>/dev/null || true
                log_info "Stopped matching processes"
            else
                log_warn "No proxy process found"
            fi
        fi
    fi
}

# Restore original provider URLs
restore_providers() {
    log_info "Restoring original provider base URLs..."

    # Check if state file exists
    if [ ! -f "$STATE_FILE" ]; then
        log_warn "No state file found at $STATE_FILE - nothing to restore"
        return 0
    fi

    # Check if backup exists
    local backup_file="$CONFIG_DIR/providers.backup.json"
    if [ ! -f "$backup_file" ]; then
        log_warn "No backup file found at $backup_file - nothing to restore"
        return 0
    fi

    # Restore from backup
    node -e "
        const fs = require('fs');
        const backup = JSON.parse(fs.readFileSync('$backup_file', 'utf8'));
        const config = JSON.parse(fs.readFileSync('$OPENCLAW_CONFIG', 'utf8'));

        if (!config.models) config.models = {};
        if (!config.models.providers) config.models.providers = {};

        let restored = [];
        for (const [provider, cfg] of Object.entries(backup)) {
            if (config.models.providers[provider] && cfg.baseUrl) {
                config.models.providers[provider].baseUrl = cfg.baseUrl;
                restored.push(provider);
            }
        }

        fs.writeFileSync('$OPENCLAW_CONFIG', JSON.stringify(config, null, 2));
        console.log('Restored providers:', restored.join(', '));
    "

    log_info "Provider base URLs restored from backup"
}

# Update state file to disabled
update_state() {
    if [ -f "$STATE_FILE" ]; then
        node -e "
            const fs = require('fs');
            const state = JSON.parse(fs.readFileSync('$STATE_FILE', 'utf8'));
            state.enabled = false;
            state.disabledAt = new Date().toISOString();
            fs.writeFileSync('$STATE_FILE', JSON.stringify(state, null, 2));
        "
        log_info "State updated to disabled"
    fi
}

# Main
main() {
    log_info "Disabling LLM proxy..."
    echo ""

    # Check if state file exists and proxy is enabled
    if [ -f "$STATE_FILE" ]; then
        local current_enabled=$(node -e "
            const state = require('$STATE_FILE');
            console.log(state.enabled ? 'true' : 'false');
        " 2>/dev/null || echo "false")

        if [ "$current_enabled" = "false" ]; then
            log_warn "Proxy is already disabled"
            stop_proxy  # Still try to stop any running process
            exit 0
        fi
    else
        log_warn "No state file found - attempting cleanup anyway"
    fi

    # Execute steps
    restore_providers || true  # Don't fail if restore fails
    stop_proxy || true         # Don't fail if stop fails
    update_state || true       # Don't fail if state update fails

    echo ""
    log_info "LLM proxy disabled successfully!"
    log_info "Provider URLs have been restored to their original values"
    log_info "Run 'proxy-status.sh' to verify"
}

main "$@"
