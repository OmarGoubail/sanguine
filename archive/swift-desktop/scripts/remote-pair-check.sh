#!/bin/zsh
# Runs sanguine-access-check --remote against scripts/remote-pair-fixture.py, a TEST DOUBLE of the planned private
# HTTPS deployment, on loopback. Needs passwordless sudo to map two test names to 127.0.0.1 in /etc/hosts for the run
# (and to trust a throwaway CA for the trusted-chain check). Removes both afterwards.
#   scripts/remote-pair-check.sh [CHECK_BINARY]
set -euo pipefail
here=${0:A:h}/..
check=${1:-$here/.build/release/sanguine-access-check}
host=callisto-test-double.tail0000.ts.net
other=remote-test-double.example
d=$(mktemp -d)
ca_name="Sanguine remote check CA $(date +%s)"
trusted=0; fixture=0; hosts=0
cleanup() {
  [[ $fixture != 0 ]] && kill $fixture 2>/dev/null || true
  if [[ $trusted == 1 ]]; then
    sudo -n security remove-trusted-cert -d $d/ca.pem 2>/dev/null || true
    sudo -n security delete-certificate -c "$ca_name" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
  fi
  if [[ $hosts == 1 ]]; then sudo -n sed -i '' '/# sanguine-remote-test-double$/d' /etc/hosts; sudo -n dscacheutil -flushcache; fi
  print "cleanup: hosts entries $(grep -c sanguine-remote-test-double /etc/hosts || true), CA $(security find-certificate -c "$ca_name" /Library/Keychains/System.keychain >/dev/null 2>&1 && print present || print gone)"
  rm -rf $d
}
trap cleanup EXIT
sudo -n true || { print "UNEXECUTED: needs passwordless sudo for /etc/hosts"; exit 2; }
print "127.0.0.1 $host other.$host $other # sanguine-remote-test-double" | sudo -n tee -a /etc/hosts >/dev/null; hosts=1
sudo -n dscacheutil -flushcache
cd $d
key() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 "$@" 2>/dev/null }
# The planned deployment: a stable self-signed P-256 leaf. Its pin travels in the library link.
key -keyout self.key -out self.pem -subj /CN=$host -addext "subjectAltName=DNS:$host,DNS:$other"
print "sha256:$(openssl x509 -in self.pem -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64 | tr '+/' '-_' | tr -d '=')" > self.pin
key -keyout ca.key -out ca.pem -subj "/CN=$ca_name" -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign
if sudo -n security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain ca.pem 2>/dev/null; then
  trusted=1
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key -out leaf.csr -subj /CN=$host 2>/dev/null
  print "subjectAltName=DNS:$host\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature" > leaf.ext
  openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 1 -extfile leaf.ext 2>/dev/null
fi
/usr/bin/python3 -I $here/scripts/remote-pair-fixture.py $d $host &
fixture=$!
for i in {1..50}; do [[ -s ports.json ]] && break; sleep 0.1; done
print "link for the app: sanguine://library?v=1&o=https://$host:$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["good"])' ports.json)&pin=$(cat self.pin)"
$check --remote $d $host $other
