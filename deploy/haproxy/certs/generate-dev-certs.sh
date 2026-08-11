#!/usr/bin/env bash
# Generate a self-signed PEM for local HAProxy TLS / QUIC development.
# Output: deploy/haproxy/certs/mtds.pem  (cert + key concatenated; HAProxy format)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_PEM="${SCRIPT_DIR}/mtds.pem"
KEY_TMP="$(mktemp)"
CRT_TMP="$(mktemp)"
trap 'rm -f "${KEY_TMP}" "${CRT_TMP}"' EXIT

DAYS="${MTDS_DEV_CERT_DAYS:-825}"
CN="${MTDS_DEV_CERT_CN:-localhost}"

if ! command -v openssl >/dev/null 2>&1; then
  echo "ERROR: openssl is required" >&2
  exit 1
fi

echo "==> Generating self-signed cert for CN=${CN} (days=${DAYS})"

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${KEY_TMP}" \
  -out "${CRT_TMP}" \
  -days "${DAYS}" \
  -subj "/CN=${CN}" \
  -addext "subjectAltName=DNS:localhost,DNS:mtds-a,DNS:mtds-b,IP:127.0.0.1"

cat "${CRT_TMP}" "${KEY_TMP}" > "${OUT_PEM}"
chmod 600 "${OUT_PEM}"

echo "OK: wrote ${OUT_PEM}"
echo "    Mount this file at /etc/haproxy/certs/mtds.pem inside the HAProxy container."
echo "    For browsers/SDK trust: import the certificate or disable verification in tests only."
