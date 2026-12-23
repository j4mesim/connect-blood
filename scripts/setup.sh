#!/usr/bin/env bash
# setup.sh installs the pinned Blood, buf and Connect conformance suite into target/tools, where check.sh looks first. A
# tool whose version already matches is left alone.
#
#   bash scripts/setup.sh
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/scripts/versions.sh"

if [[ $(uname -sm) != "Linux x86_64" ]]; then
	echo "setup.sh only knows Linux x86_64; install Blood $BLOOD_VERSION, buf $BUF_VERSION and connectconformance $SUITE_VERSION yourself" >&2
	exit 1
fi

# fetch URL SHA256 FILE: downloads a file and checks it.
fetch() {
	mkdir -p "$(dirname "$3")"
	curl -fsSL -o "$3" "$1"
	echo "$2  $3" | sha256sum -c --quiet
}

if ! has_blood; then
	fetch "https://github.com/anomalyco/blood/releases/download/v$BLOOD_VERSION/blood-$BLOOD_VERSION-linux-x86_64.tar.gz" \
		"$BLOOD_SHA256" "$tools/blood.tar.gz"
	mkdir -p "$tools/blood" && tar xzf "$tools/blood.tar.gz" -C "$tools/blood"
fi
if ! has_buf; then
	fetch "https://github.com/bufbuild/buf/releases/download/v$BUF_VERSION/buf-Linux-x86_64" "$BUF_SHA256" "$tools/buf/buf"
	chmod +x "$tools/buf/buf"
fi
if ! has_suite; then
	fetch "https://github.com/connectrpc/conformance/releases/download/v$SUITE_VERSION/connectconformance-v$SUITE_VERSION-Linux-x86_64.tar.gz" \
		"$SUITE_SHA256" "$tools/suite.tar.gz"
	mkdir -p "$tools/suite" && tar xzf "$tools/suite.tar.gz" -C "$tools/suite"
fi
hash -r
has_blood && has_buf && has_suite
