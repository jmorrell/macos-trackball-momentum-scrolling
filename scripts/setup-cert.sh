#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${1:-TrackballScroll Local}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -Fq "\"${CERT_NAME}\""; then
    echo "Code signing certificate \"${CERT_NAME}\" already exists and is valid."
    exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

cat > "${TMP_DIR}/cert.cfg" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}

[ codesign_ext ]
basicConstraints = critical,CA:FALSE
keyUsage         = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

echo "Generating local self-signed code signing certificate \"${CERT_NAME}\"..."
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TMP_DIR}/key.pem" \
    -out "${TMP_DIR}/cert.pem" \
    -days 3650 \
    -config "${TMP_DIR}/cert.cfg" 2>/dev/null

# Package into PKCS#12 (using legacy algorithm flags for macOS Keychain compatibility)
openssl pkcs12 -export \
    -inkey "${TMP_DIR}/key.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -out "${TMP_DIR}/cert.p12" \
    -passout pass:trackballscroll \
    -legacy 2>/dev/null || \
openssl pkcs12 -export \
    -inkey "${TMP_DIR}/key.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -out "${TMP_DIR}/cert.p12" \
    -passout pass:trackballscroll 2>/dev/null

echo "Importing into login keychain..."
security import "${TMP_DIR}/cert.p12" -k "${KEYCHAIN}" -P trackballscroll -T /usr/bin/codesign

echo "Marking certificate trusted for code signing (macOS may prompt for your login password)..."
security add-trusted-cert -p codeSign -k "${KEYCHAIN}" "${TMP_DIR}/cert.pem"

echo ""
echo "Done! Verifying code signing identity:"
security find-identity -v -p codesigning | grep -F "${CERT_NAME}" || true
echo ""
echo "Now run 'make install', grant Accessibility permission ONCE, and all future rebuilds will keep it."
