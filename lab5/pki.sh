#!/usr/bin/env bash
# =============================================================================
# Laboratory work nr. 5 - Internal PKI with OpenSSL (RSA signatures)
#
# Usage:
#   ./pki.sh init                       create root CA (4096-bit key, 3650 days)
#   ./pki.sh issue  <user>              create user key (2048-bit) + cert (365 days)
#   ./pki.sh sign   <user> <file>       sign a file with the user's private key
#   ./pki.sh verify <user> <file>       verify the signature of a file
#   ./pki.sh revoke <user>              revoke the user's certificate, update CRL
#   ./pki.sh list                       show all issued certificates and status
#   ./pki.sh demo                       run the whole scenario automatically
#   ./pki.sh clean                      delete everything
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pki"
CA="$ROOT/ca"
USERS="$ROOT/users"
CNF="$CA/openssl.cnf"

CA_BITS=4096      # requirement: CA key 4096 bits
CA_DAYS=3650      # requirement: CA certificate 10 years
USER_BITS=2048    # requirement: user key >= 2048 bits
USER_DAYS=365     # requirement: user certificate 365 days

msg() { echo -e "\n\033[1;34m==> $*\033[0m"; }
err() { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }

# -----------------------------------------------------------------------------
# init: build the CA directory structure, config, root key, self-signed cert
# -----------------------------------------------------------------------------
cmd_init() {
  [[ -f "$CA/ca.crt" ]] && err "CA already exists. Run './pki.sh clean' first."

  msg "Creating CA directory structure"
  mkdir -p "$CA"/{private,newcerts,crl} "$USERS"
  chmod 700 "$CA/private"
  : > "$CA/index.txt"              # database of issued certificates
  echo 1000 > "$CA/serial"         # next certificate serial number
  echo 1000 > "$CA/crlnumber"      # next CRL number

  msg "Writing OpenSSL configuration"
  cat > "$CNF" <<EOF
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = $CA
database          = \$dir/index.txt
serial            = \$dir/serial
crlnumber         = \$dir/crlnumber
new_certs_dir     = \$dir/newcerts
certificate       = \$dir/ca.crt
private_key       = \$dir/private/ca.key
default_md        = sha256
default_days      = $USER_DAYS
default_crl_days  = 30
unique_subject    = no
policy            = policy_any
x509_extensions   = user_cert

[ policy_any ]
countryName         = optional
organizationName    = optional
commonName          = supplied

[ req ]
distinguished_name  = req_dn
prompt              = no
default_md          = sha256

[ req_dn ]
CN = placeholder

[ v3_ca ]
subjectKeyIdentifier   = hash
authorityKeyIdentifier = keyid:always
basicConstraints       = critical, CA:TRUE
keyUsage               = critical, keyCertSign, cRLSign

[ user_cert ]
subjectKeyIdentifier   = hash
authorityKeyIdentifier = keyid,issuer
basicConstraints       = CA:FALSE
keyUsage               = critical, digitalSignature, nonRepudiation
EOF

  msg "Generating CA private key (RSA $CA_BITS bits)"
  openssl genrsa -out "$CA/private/ca.key" $CA_BITS
  chmod 400 "$CA/private/ca.key"

  msg "Creating self-signed CA certificate ($CA_DAYS days)"
  openssl req -config "$CNF" -x509 -new -sha256 \
      -key "$CA/private/ca.key" -days $CA_DAYS \
      -extensions v3_ca \
      -subj "/O=Lab PKI/CN=Lab Root CA" \
      -out "$CA/ca.crt"

  update_crl
  msg "CA ready:"
  openssl x509 -in "$CA/ca.crt" -noout -subject -issuer -dates
  openssl x509 -in "$CA/ca.crt" -noout -text | grep "Public-Key"
}

# -----------------------------------------------------------------------------
# (re)generate the Certificate Revocation List and a CA+CRL bundle for checks
# -----------------------------------------------------------------------------
update_crl() {
  openssl ca -config "$CNF" -gencrl -out "$CA/crl/ca.crl.pem" 2>/dev/null
  cat "$CA/ca.crt" "$CA/crl/ca.crl.pem" > "$CA/ca_and_crl.pem"
}

need_ca()   { [[ -f "$CA/ca.crt" ]] || err "No CA. Run './pki.sh init' first."; }
need_user() { [[ -f "$USERS/$1/$1.crt" ]] || err "User '$1' has no certificate. Run './pki.sh issue $1'."; }

# -----------------------------------------------------------------------------
# issue: user private key -> CSR -> certificate signed by the CA
# -----------------------------------------------------------------------------
cmd_issue() {
  local u="${1:-}"; [[ -n "$u" ]] || err "Usage: $0 issue <user>"
  need_ca
  [[ -d "$USERS/$u" ]] && err "User '$u' already exists."
  mkdir -p "$USERS/$u"

  msg "Generating private key for '$u' (RSA $USER_BITS bits)"
  openssl genrsa -out "$USERS/$u/$u.key" $USER_BITS
  chmod 400 "$USERS/$u/$u.key"

  msg "Creating certificate signing request (CSR)"
  openssl req -config "$CNF" -new -sha256 \
      -key "$USERS/$u/$u.key" \
      -subj "/O=Lab PKI/CN=$u" \
      -out "$USERS/$u/$u.csr"

  msg "CA signs the CSR (valid $USER_DAYS days)"
  openssl ca -config "$CNF" -batch -notext \
      -in "$USERS/$u/$u.csr" -days $USER_DAYS \
      -extensions user_cert \
      -out "$USERS/$u/$u.crt" 2>/dev/null

  openssl x509 -in "$USERS/$u/$u.crt" -noout -subject -issuer -serial -dates
  openssl x509 -in "$USERS/$u/$u.crt" -noout -text | grep "Public-Key"
}

# -----------------------------------------------------------------------------
# sign: SHA-256 hash of the file, encrypted with the user's private key
# -----------------------------------------------------------------------------
cmd_sign() {
  local u="${1:-}" f="${2:-}"
  [[ -n "$u" && -f "$f" ]] || err "Usage: $0 sign <user> <file>"
  need_user "$u"
  msg "User '$u' signs '$f'"
  openssl dgst -sha256 -sign "$USERS/$u/$u.key" -out "$f.sig" "$f"
  echo "Signature written to $f.sig ($(stat -c %s "$f.sig") bytes)"
}

# -----------------------------------------------------------------------------
# verify: (1) certificate chain + revocation, (2) signature on the file
# -----------------------------------------------------------------------------
cmd_verify() {
  local u="${1:-}" f="${2:-}"
  [[ -n "$u" && -f "$f" && -f "$f.sig" ]] || err "Usage: $0 verify <user> <file>   (needs <file>.sig)"
  need_user "$u"

  msg "Step 1: check certificate (issued by our CA, not expired, not revoked)"
  if ! openssl verify -crl_check -CAfile "$CA/ca_and_crl.pem" "$USERS/$u/$u.crt"; then
    echo -e "\033[1;31mSIGNATURE NOT TRUSTED: certificate is invalid or revoked.\033[0m"
    return 1
  fi

  msg "Step 2: check signature of '$f'"
  openssl x509 -in "$USERS/$u/$u.crt" -pubkey -noout > "$USERS/$u/$u.pub"
  if openssl dgst -sha256 -verify "$USERS/$u/$u.pub" -signature "$f.sig" "$f"; then
    echo -e "\033[1;32mSIGNATURE VALID and certificate trusted.\033[0m"
  else
    echo -e "\033[1;31mSIGNATURE INVALID (file modified or wrong signer).\033[0m"
    return 1
  fi
}

# -----------------------------------------------------------------------------
# revoke: mark certificate as revoked in the CA database and publish new CRL
# -----------------------------------------------------------------------------
cmd_revoke() {
  local u="${1:-}"; [[ -n "$u" ]] || err "Usage: $0 revoke <user>"
  need_user "$u"
  msg "Revoking certificate of '$u'"
  openssl ca -config "$CNF" -revoke "$USERS/$u/$u.crt" 2>&1 | grep -v "^Using config" || true
  update_crl
  msg "Updated CRL:"
  openssl crl -in "$CA/crl/ca.crl.pem" -noout -text | sed -n '/Revoked Certificates/,$p' | head -n 8
}

cmd_list() {
  need_ca
  msg "CA database (V = valid, R = revoked)"
  cat "$CA/index.txt"
}

# -----------------------------------------------------------------------------
# demo: complete scenario from the assignment
# -----------------------------------------------------------------------------
cmd_demo() {
  cmd_clean
  cmd_init
  cmd_issue alice
  cmd_issue bob

  local doc="$ROOT/document.txt"
  echo "This is an important contract. Signed by Alice." > "$doc"

  cmd_sign alice "$doc"
  cmd_verify alice "$doc"

  msg "TEST: tamper with the document -> verification must fail"
  cp "$doc" "$doc.bak"; echo "extra line" >> "$doc"
  cmd_verify alice "$doc" || true
  mv "$doc.bak" "$doc"

  msg "TEST: Bob's certificate cannot verify Alice's signature"
  cmd_verify bob "$doc" || true

  cmd_revoke alice
  msg "TEST: after revocation Alice's signature is no longer trusted"
  cmd_verify alice "$doc" || true

  cmd_list
}

cmd_clean() { rm -rf "$ROOT"; echo "PKI directory removed."; }

case "${1:-}" in
  init)   cmd_init ;;
  issue)  shift; cmd_issue  "$@" ;;
  sign)   shift; cmd_sign   "$@" ;;
  verify) shift; cmd_verify "$@" ;;
  revoke) shift; cmd_revoke "$@" ;;
  list)   cmd_list ;;
  demo)   cmd_demo ;;
  clean)  cmd_clean ;;
  *) sed -n '2,14p' "$0" ;;
esac
