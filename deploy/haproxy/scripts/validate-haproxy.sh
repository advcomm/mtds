#!/usr/bin/env bash
# Validate MTDS HAProxy configuration and QUIC/HTTP/3 build capability.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HAPROXY_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONFIG="${1:-${HAPROXY_DIR}/haproxy.cfg}"
REQUIRE_HTTP3="${MTDS_REQUIRE_HTTP3:-1}"
HAPROXY_BIN="${HAPROXY:-haproxy}"

usage() {
  cat <<EOF
Usage: $(basename "$0") [config-file]

Validates HAProxy config syntax and (by default) that the binary supports
QUIC / HTTP/3 / OpenSSL QUIC capability.

Environment:
  HAPROXY              Path to haproxy binary (default: haproxy on PATH)
  MTDS_REQUIRE_HTTP3   Set to 0 to skip QUIC/HTTP/3 capability check
                       (default: 1 — fail if HTTP/3 expected but unavailable)

Examples:
  $(basename "$0")
  $(basename "$0") ${HAPROXY_DIR}/haproxy.dev.cfg
  MTDS_REQUIRE_HTTP3=0 $(basename "$0") ./haproxy.cfg
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if ! command -v "${HAPROXY_BIN}" >/dev/null 2>&1; then
  echo "ERROR: haproxy binary not found (${HAPROXY_BIN})" >&2
  exit 1
fi

if [[ ! -f "${CONFIG}" ]]; then
  echo "ERROR: config not found: ${CONFIG}" >&2
  exit 1
fi

echo "==> Using haproxy: $(command -v "${HAPROXY_BIN}")"
echo "==> Checking config: ${CONFIG}"

# Syntax check (non-executing). May still fail if quic bind is present but
# the binary lacks QUIC — treat that as a validation failure when required.
if ! "${HAPROXY_BIN}" -c -f "${CONFIG}"; then
  echo "ERROR: haproxy -c failed for ${CONFIG}" >&2
  exit 1
fi
echo "OK: config syntax accepted"

echo "==> Inspecting build features (haproxy -vv)"
VV="$("${HAPROXY_BIN}" -vv 2>&1 || true)"
echo "${VV}"

has_quic=0
has_openssl_quic=0
has_http3=0

# Feature strings vary by branch/vendor; match broadly.
if echo "${VV}" | grep -Eiq 'quic|USE_QUIC|QUIC_OPENSSL|OpenSSL.?QUIC|quictls|http/?3|h3'; then
  # Narrower flags:
  if echo "${VV}" | grep -Eiq 'USE_QUIC|QUIC_OPENSSL|quic support|Features:.*QUIC|\+QUIC'; then
    has_quic=1
  fi
  if echo "${VV}" | grep -Eiq 'QUIC_OPENSSL|OpenSSL.?QUIC|quictls|openssl.*quic'; then
    has_openssl_quic=1
  fi
  if echo "${VV}" | grep -Eiq 'http/?3|\bh3\b|QUIC'; then
    has_http3=1
  fi
  # If any QUIC-related token appeared, treat as HTTP/3-capable unless all narrow fails.
  if [[ "${has_quic}" -eq 0 && "${has_openssl_quic}" -eq 0 ]]; then
    # Loose match still found something — accept as soft positive for capability.
    has_quic=1
    has_http3=1
  fi
fi

# Also detect presence of quic bind in config as "HTTP/3 expected".
config_expects_h3=0
if grep -Eiq 'bind[[:space:]]+quic|alpn[[:space:]]+h3|alpn h3' "${CONFIG}"; then
  config_expects_h3=1
fi

echo "==> Summary"
echo "    config_expects_http3=${config_expects_h3}"
echo "    binary_quic=${has_quic}"
echo "    binary_openssl_quic=${has_openssl_quic}"
echo "    binary_http3_signal=${has_http3}"
echo "    MTDS_REQUIRE_HTTP3=${REQUIRE_HTTP3}"

if [[ "${REQUIRE_HTTP3}" == "1" ]]; then
  if [[ "${config_expects_h3}" -eq 1 ]]; then
    if [[ "${has_quic}" -eq 0 && "${has_openssl_quic}" -eq 0 && "${has_http3}" -eq 0 ]]; then
      echo "ERROR: HTTP/3 is expected (quic/h3 in config) but haproxy -vv does not report QUIC/OpenSSL QUIC/HTTP/3 support." >&2
      echo "       Deploy a QUIC-enabled HAProxy build, or set MTDS_REQUIRE_HTTP3=0 only for non-HTTP/3 experiments." >&2
      exit 1
    fi
  fi
fi

echo "OK: HAProxy validation passed"
exit 0
