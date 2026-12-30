#!/bin/zsh
# Runs sanguine-access-check --tls against disposable loopback HTTPS fixtures (scripts/access-fixture.py, a TEST DOUBLE).
#   scripts/access-tls-check.sh [CHECK_BINARY]
# Makes a throwaway CA, a leaf it signs, a self-signed key and an unrelated key in a temporary folder.
# With passwordless sudo, it trusts the CA in the System keychain for the run and removes it afterwards.
# Without it, the trusted-chain checks report UNEXECUTED.
set -euo pipefail
here=${0:A:h}/..
check=${1:-$here/.build/release/sanguine-access-check}
d=$(mktemp -d)
ca_name="Sanguine access check CA $(date +%s)"
trusted=0
fixture=0
cleanup() {
  [[ $fixture != 0 ]] && kill $fixture 2>/dev/null || true
  if [[ $trusted == 1 ]]; then
    sudo -n security remove-trusted-cert -d $d/ca.pem 2>/dev/null || true
    sudo -n security delete-certificate -c "$ca_name" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
    print "trust removed: $(security find-certificate -c "$ca_name" /Library/Keychains/System.keychain >/dev/null 2>&1 && print still-present || print yes)"
  fi
  rm -rf $d
}
trap cleanup EXIT
cd $d
key() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 "$@" 2>/dev/null }
key -keyout ca.key -out ca.pem -subj "/CN=$ca_name" -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr -subj /CN=127.0.0.1 2>/dev/null
print 'subjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature' > leaf.ext
openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 1 -extfile leaf.ext 2>/dev/null
key -keyout self.key -out self.pem -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1
key -keyout other.key -out other.pem -subj /CN=other
for k in leaf self other; do
  print "sha256/$(openssl x509 -in $k.pem -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)" > $k.pin
done
if sudo -n true 2>/dev/null && sudo -n security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain ca.pem 2>/dev/null; then
  trusted=1; touch trusted
fi
/usr/bin/python3 -I $here/scripts/access-fixture.py $d &
fixture=$!
for i in {1..50}; do [[ -s ports.json ]] && break; sleep 0.1; done
$check --tls $d
