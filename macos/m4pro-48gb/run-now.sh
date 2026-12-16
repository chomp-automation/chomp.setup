#!/bin/bash
# Starts the local AI server and the coding agent together.
# Ctrl+C (or closing the terminal, or the agent exiting) stops both.
#
# Usage:
#   run-now.sh [project-dir]
#
# project-dir defaults to the directory you run the script from.
#
# Optional environment variables:
#   LOCAL_AI_BIN   folder holding qwen-server and qwen-code (default: $HOME/.local/bin)
#   LOCAL_AI_PORT  port the server listens on (default: 8000, same as install-local-ai.sh)
#   LOCAL_AI_WAIT  seconds to wait for the server to answer (default: 240)
set -euo pipefail

BIN_DIR="${LOCAL_AI_BIN:-$HOME/.local/bin}"
PORT="${LOCAL_AI_PORT:-8000}"
WAIT="${LOCAL_AI_WAIT:-240}"
LOG_DIR="$HOME/.local/share/qwen-local"
LOG="$LOG_DIR/server.log"
SERVER_BIN="$BIN_DIR/qwen-server"
CODE_BIN="$BIN_DIR/qwen-code"

fail() { echo "ERROR: $*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || fail "This script is for macOS."
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 1023 && PORT < 65536 )) || fail "LOCAL_AI_PORT must be a number between 1024 and 65535."

PROJECT_DIR="${1:-$PWD}"
[[ -d "$PROJECT_DIR" ]] || fail "Project folder not found: $PROJECT_DIR"
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"

[[ -x "$CODE_BIN" ]] || fail "Missing $CODE_BIN. Run install-local-ai.sh first (or set LOCAL_AI_BIN to the folder that holds qwen-server and qwen-code)."

URL="http://127.0.0.1:$PORT/v1/models"

SERVER_PID=""
SERVER_RUNNING=""

if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  if curl -fsS --max-time 2 "$URL" >/dev/null 2>&1; then
    echo "A local AI server is already running on 127.0.0.1:$PORT. Skipping server start."
    SERVER_RUNNING=1
  else
    fail "Port $PORT is already in use, but nothing is answering as the AI server. Stop the other process, or set LOCAL_AI_PORT."
  fi
else
  [[ -x "$SERVER_BIN" ]] || fail "Missing $SERVER_BIN. Run install-local-ai.sh first (or set LOCAL_AI_BIN to the folder that holds qwen-server and qwen-code)."
fi

cleanup() {
  local status=$?
  trap '' EXIT INT TERM HUP
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    echo
    echo "Stopping local AI server..."
    # The server runs in its own process group, so this also stops any children it started.
    kill -TERM -- "-$SERVER_PID" 2>/dev/null || kill -TERM "$SERVER_PID" 2>/dev/null || true
    for _ in $(seq 1 40); do
      kill -0 "$SERVER_PID" 2>/dev/null || break
      sleep 0.25
    done
    kill -KILL -- "-$SERVER_PID" 2>/dev/null || kill -KILL "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    echo "Server stopped."
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [[ -z "$SERVER_RUNNING" ]]; then
  mkdir -p "$LOG_DIR"
  echo "Starting local AI server on 127.0.0.1:$PORT (log: $LOG)"
  # Job control gives the server its own process group, so Ctrl+C reaches only this script.
  set -m
  "$SERVER_BIN" </dev/null >"$LOG" 2>&1 &
  SERVER_PID=$!
  set +m

  echo -n "Waiting for the server"
  for _ in $(seq 1 "$WAIT"); do
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
      echo
      tail -20 "$LOG" >&2 || true
      SERVER_PID=""
      fail "The server exited during startup. See $LOG"
    fi
    if curl -fsS --max-time 2 "$URL" >/dev/null 2>&1; then
      echo
      echo "Server is ready."
      break
    fi
    echo -n "."
    sleep 1
  done

  if ! curl -fsS --max-time 2 "$URL" >/dev/null 2>&1; then
    echo
    fail "The server did not answer within ${WAIT}s. See $LOG (set LOCAL_AI_WAIT to wait longer)."
  fi
fi

if [[ -n "$SERVER_RUNNING" ]]; then
  echo "Starting coding agent in $PROJECT_DIR"
else
  echo "Starting coding agent in $PROJECT_DIR"
  echo "Press Ctrl+C or exit the agent to stop both."
fi
echo
cd "$PROJECT_DIR"
# Not exec: the EXIT trap must run afterwards to stop the server.
"$CODE_BIN"
