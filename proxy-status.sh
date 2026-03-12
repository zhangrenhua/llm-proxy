#!/bin/bash
# proxy-status.sh - Check the status of the LLM proxy
#
# This script prints:
# 1. Whether the proxy is running
# 2. The current proxy URL
# 3. Whether URLs are currently redirected

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_DIR="$SCRIPT_DIR/config"
STATE_FILE="$CONFIG_DIR/state.json"
OPENCLAW_CONFIG="$HOME/.openclaw/openclaw.json"
PROXY_HOST="127.0.0.1"
PROXY_PORT="${LLM_PROXY_PORT:-4318}"
PROXY_BASE_URL="http://$PROXY_HOST:$PROXY_PORT"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Check if proxy process is running
check_process_running() {
    local running=false
    local pid=""
    local process_type=""

    if command -v pm2 &> /dev/null; then
        if pm2 describe llm-proxy &> /dev/null; then
            running=true
            pid=$(pm2 describe llm-proxy 2>/dev/null | grep -E "^\s*pid\s+" | awk '{print $4}' || echo "")
            process_type="PM2"
        fi
    fi

    if [ "$running" = "false" ]; then
        if [ -f "$SCRIPT_DIR/logs/proxy.pid" ]; then
            pid=$(cat "$SCRIPT_DIR/logs/proxy.pid")
            if kill -0 "$pid" 2>/dev/null; then
                running=true
                process_type="nohup"
            fi
        fi
    fi

    if [ "$running" = "false" ]; then
        pid=$(pgrep -f "node.*server.mjs" 2>/dev/null | head -1 || echo "")
        if [ -n "$pid" ]; then
            running=true
            process_type="standalone"
        fi
    fi

    echo "$running|$pid|$process_type"
}

# Check if proxy health endpoint responds
check_health() {
    curl -s --max-time 2 "http://$PROXY_HOST:$PROXY_PORT/health" 2>/dev/null
}

# Check if providers are redirected to proxy
check_redirects() {
    if [ ! -f "$OPENCLAW_CONFIG" ]; then
        echo "no-config"
        return
    fi

    node -e "
        const fs = require('fs');
        const config = JSON.parse(fs.readFileSync('$OPENCLAW_CONFIG', 'utf8'));
        const providers = config.models?.providers || {};
        
        const redirected = [];
        const notRedirected = [];
        
        for (const [name, cfg] of Object.entries(providers)) {
            if (cfg.baseUrl) {
                if (cfg.baseUrl.includes('127.0.0.1:$PROXY_PORT') || cfg.baseUrl.includes('localhost:$PROXY_PORT')) {
                    redirected.push(name);
                } else {
                    notRedirected.push(name);
                }
            }
        }
        
        console.log(JSON.stringify({
            redirected,
            notRedirected,
            anyRedirected: redirected.length > 0,
            allRedirected: notRedirected.length === 0 && redirected.length > 0
        }));
    "
}

# Find newest log file
find_newest_log() {
    local logs_dir="$SCRIPT_DIR/logs"
    if [ -d "$logs_dir" ]; then
        local newest=$(ls -t "$logs_dir"/*.jsonl 2>/dev/null | head -1)
        if [ -n "$newest" ]; then
            echo "$newest"
            return
        fi
    fi
    echo "none"
}

# Main
main() {
    echo -e "${CYAN}════════════════════════════════════════${NC}"
    echo -e "${CYAN}       LLM Proxy Status${NC}"
    echo -e "${CYAN}════════════════════════════════════════${NC}"
    echo ""

    # Check process status
    local process_info=$(check_process_running)
    local running=$(echo "$process_info" | cut -d'|' -f1)
    local pid=$(echo "$process_info" | cut -d'|' -f2)
    local process_type=$(echo "$process_info" | cut -d'|' -f3)

    echo -e "${CYAN}Process Status:${NC}"
    if [ "$running" = "true" ]; then
        echo -e "  Status:  ${GREEN}● Running${NC}"
        echo -e "  PID:     $pid"
        echo -e "  Type:    $process_type"
    else
        echo -e "  Status:  ${RED}○ Not running${NC}"
    fi
    echo ""

    # Check health
    echo -e "${CYAN}Health Check:${NC}"
    local health=$(check_health)
    if [ -n "$health" ]; then
        echo -e "  Status:  ${GREEN}● Healthy${NC}"
        echo -e "  URL:     $PROXY_BASE_URL"
        echo "$health" | node -e "
            const data = JSON.parse(require('fs').readFileSync(0, 'utf8'));
            console.log('  Upstreams:', data.upstreamCount || 'N/A');
        " 2>/dev/null || true
    else
        echo -e "  Status:  ${RED}○ Not responding${NC}"
        echo -e "  URL:     $PROXY_BASE_URL"
    fi
    echo ""

    # Check redirects
    echo -e "${CYAN}URL Redirects:${NC}"
    local redirect_info=$(check_redirects)
    if [ "$redirect_info" = "no-config" ]; then
        echo -e "  ${YELLOW}⚠ OpenClaw config not found${NC}"
    else
        echo "$redirect_info" | node -e "
            const data = JSON.parse(require('fs').readFileSync(0, 'utf8'));
            
            if (data.allRedirected) {
                console.log('  Status: ${GREEN}● All providers redirected${NC}');
            } else if (data.anyRedirected) {
                console.log('  Status: ${YELLOW}● Partially redirected${NC}');
            } else {
                console.log('  Status: ${RED}○ Not redirected${NC}');
            }
            
            if (data.redirected.length > 0) {
                console.log('  Redirected:', data.redirected.join(', '));
            }
            if (data.notRedirected.length > 0) {
                console.log('  Original:', data.notRedirected.join(', '));
            }
        " 2>/dev/null || echo -e "  ${YELLOW}Unable to parse redirect info${NC}"
    fi
    echo ""

    # Check state file
    echo -e "${CYAN}State File:${NC}"
    if [ -f "$STATE_FILE" ]; then
        local enabled=$(node -e "
            const state = require('$STATE_FILE');
            console.log(state.enabled ? 'true' : 'false');
        " 2>/dev/null || echo "unknown")

        if [ "$enabled" = "true" ]; then
            echo -e "  Mode:    ${GREEN}● Enabled${NC}"
        elif [ "$enabled" = "false" ]; then
            echo -e "  Mode:    ${RED}○ Disabled${NC}"
        else
            echo -e "  Mode:    ${YELLOW}Unknown${NC}"
        fi
        echo -e "  Path:    $STATE_FILE"
    else
        echo -e "  ${YELLOW}⚠ No state file found${NC}"
        echo -e "  Run proxy-enable.sh to create one"
    fi
    echo ""

    # Show newest log
    echo -e "${CYAN}Log Files:${NC}"
    local newest_log=$(find_newest_log)
    if [ "$newest_log" != "none" ]; then
        echo -e "  Newest:  $newest_log"
        local log_lines=$(wc -l < "$newest_log" 2>/dev/null | tr -d ' ')
        echo -e "  Entries: $log_lines"
    else
        echo -e "  ${YELLOW}No log files found${NC}"
    fi
    echo ""

    # Summary
    echo -e "${CYAN}════════════════════════════════════════${NC}"
    if [ "$running" = "true" ] && [ -n "$health" ]; then
        echo -e "${GREEN}✓ Proxy is running and healthy${NC}"
    else
        echo -e "${RED}✗ Proxy is not running${NC}"
    fi
    echo -e "${CYAN}════════════════════════════════════════${NC}"
}

main "$@"
