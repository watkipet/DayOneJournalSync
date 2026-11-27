#!/bin/bash
set -euo pipefail

identity_name='Journal Sync Local Signing'
keychain="$HOME/Library/Keychains/login.keychain-db"

if [[ ! -f "$keychain" ]]; then
    printf 'Login keychain not found: %s\n' "$keychain" >&2
    exit 1
fi

if ! openssl_path="$(command -v openssl)"; then
    printf 'OpenSSL is required to create the local signing identity.\n' >&2
    exit 1
fi

find_identity() {
    /usr/bin/security find-identity -p codesigning "$keychain" |
        /usr/bin/awk -v name="$identity_name" 'index($0, "\"" name "\"") { print $2; exit }'
}

identity="$(find_identity)"
if [[ -n "$identity" ]]; then
    printf '%s\n' "$identity"
    exit 0
fi

umask 077
work="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$work"' EXIT

cat > "$work/certificate.cnf" <<EOF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$identity_name
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
EOF

"$openssl_path" req -x509 -newkey rsa:3072 -sha256 -nodes -days 7300 \
    -config "$work/certificate.cnf" \
    -keyout "$work/private-key.pem" \
    -out "$work/certificate.pem" 2>/dev/null

export JOURNALSYNC_LOCAL_P12_PASSWORD="$("$openssl_path" rand -base64 24)"
"$openssl_path" pkcs12 -export \
    -inkey "$work/private-key.pem" \
    -in "$work/certificate.pem" \
    -name "$identity_name" \
    -out "$work/signing-identity.p12" \
    -passout env:JOURNALSYNC_LOCAL_P12_PASSWORD \
    -keypbe PBE-SHA1-3DES \
    -certpbe PBE-SHA1-3DES \
    -macalg sha1

/usr/bin/security import "$work/signing-identity.p12" \
    -k "$keychain" \
    -P "$JOURNALSYNC_LOCAL_P12_PASSWORD" \
    -T /usr/bin/codesign >/dev/null
unset JOURNALSYNC_LOCAL_P12_PASSWORD

identity="$(find_identity)"
if [[ -z "$identity" ]]; then
    printf 'The certificate was imported but is not available as a code-signing identity. Check the login Keychain and retry.\n' >&2
    exit 1
fi

printf '%s\n' "$identity"
