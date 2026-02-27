#!/usr/bin/env bash
set -euo pipefail

CERTS_DIR="/usr/share/elasticsearch/config/certs"

echo "Using CERTS_DIR=${CERTS_DIR}"

if [ ! -f "${CERTS_DIR}/ca/ca.crt" ]; then
  echo "Generating CA..."
  mkdir -p "${CERTS_DIR}"

  elasticsearch-certutil ca --silent --pem \
    -out "${CERTS_DIR}/ca.zip"

  unzip -o "${CERTS_DIR}/ca.zip" -d "${CERTS_DIR}"

  echo "Generating instance certificates..."

  cat > "${CERTS_DIR}/instances.yml" <<EOF
instances:
  - name: elasticsearch
    dns:
      - elasticsearch
      - localhost
    ip:
      - 127.0.0.1
  - name: kibana
    dns:
      - kibana
      - localhost
    ip:
      - 127.0.0.1
EOF

  elasticsearch-certutil cert --silent --pem \
    --in "${CERTS_DIR}/instances.yml" \
    --ca-cert "${CERTS_DIR}/ca/ca.crt" \
    --ca-key  "${CERTS_DIR}/ca/ca.key" \
    -out "${CERTS_DIR}/certs.zip"

  unzip -o "${CERTS_DIR}/certs.zip" -d "${CERTS_DIR}"

  chown -R 1000:0 "${CERTS_DIR}"
  find "${CERTS_DIR}" -type d -exec chmod 755 {} \;
  find "${CERTS_DIR}" -type f -exec chmod 644 {} \;

  echo "Certificates generated successfully."
else
  echo "Certificates already exist, skipping."
fi

