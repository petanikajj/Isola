#!/bin/sh
# Creates the self-signed "Isola Release" code-signing certificate in your login keychain, for scripts/release.sh.
# Run it ONCE, ever. macOS ties permissions such as Accessibility to the signing certificate, so releases signed
# with the same one keep users' permissions across updates; a new certificate resets them all once.
# On another Mac, import your backup instead of running this. Back it up right after: Keychain Access →
# My Certificates → Isola Release → Export, into your password manager. Keep it private: whoever has the key
# can sign an app that macOS treats as Isola. The certificate holds only the name, so releases carry nothing personal.
set -e
NAME="${1:-Isola Release}"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "\"$NAME\" already exists." >&2
    exit 1
fi
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
openssl req -x509 -newkey rsa:3072 -nodes -days 7300 -subj "/CN=$NAME" \
    -addext "basicConstraints=critical,CA:false" -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
P=$(openssl rand -hex 16)
# The older PKCS#12 encryption is what macOS's `security import` reads.
openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -name "$NAME" -passout "pass:$P" \
    -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -out "$T/id.p12"
security import "$T/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$P" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in your login keychain. Back it up now (see the top of this script)."
