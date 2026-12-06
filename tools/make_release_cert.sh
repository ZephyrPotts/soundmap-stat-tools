#!/bin/zsh
# Makes the certificate that release builds are signed with, once, and puts it in your login keychain.
#
#   tools/make_release_cert.sh
#
# Why: macOS remembers Screen Recording and Accessibility per signature. An ad-hoc signature changes with
# every build, so every update would lose those permissions. A certificate that stays the same keeps them.
# It's self-signed: macOS still shows "Open Anyway" the first time, exactly like an ad-hoc app. Nothing about
# you is in it, only the name below. Back it up (Keychain Access → My Certificates → right-click → Export):
# without it, a new certificate means users have to allow the permissions again once.
set -e
NAME="Soundmap Stat Tools Release"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "\"$NAME\" is already in your keychain."; exit 0
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/cert.p12" -passout "pass:$PASS" 2>/dev/null
# -T lets codesign use the key (macOS may still ask once: choose Always Allow)
security import "$TMP/cert.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Added \"$NAME\" to your login keychain. ./build.sh --release now signs with it."
