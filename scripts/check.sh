#!/usr/bin/env bash
# check.sh runs what CI runs. Needs scripts/setup.sh first.
#
#   bash scripts/check.sh              everything below except mutants
#   bash scripts/check.sh generate     builds the plugins and regenerates every generated/ folder
#   bash scripts/check.sh test         typechecks, and runs the tests plain and with sanitizers
#   bash scripts/check.sh fuzz         runs the property tests on many more inputs
#   bash scripts/check.sh conformance  runs Connect's conformance suite, plain and with AddressSanitizer
#   bash scripts/check.sh consumer     uses the packages from another repository, as a user would
#   bash scripts/check.sh mutants      checks that the tests notice each deliberate bug in mutants/ (edits files in place)
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/scripts/versions.sh"
if ! has_blood || ! has_buf || ! has_suite; then
	echo "needs Blood $BLOOD_VERSION, buf $BUF_VERSION and connectconformance $SUITE_VERSION: bash scripts/setup.sh" >&2
	exit 1
fi
cd "$root"
mkdir -p target
blood pkg fetch

build_plugins() {
	blood build protoc_gen_blood.main --release -o target/protoc-gen-blood
	blood build protoc_gen_connect.main --release -o target/protoc-gen-connect-blood
}

generate() {
	build_plugins
	local folder
	for folder in plugins/shared example conformance; do (cd "$folder" && buf generate); done
}

# Generated files that don't match the plugin would leave the tests checking old code.
generated_is_current() {
	generate
	[[ -z $(git status --porcelain -- '**/generated/**') ]] || {
		echo "generated files are out of date; commit what \`check.sh generate\` wrote:" >&2
		git status --short -- '**/generated/**' >&2
		return 1
	}
}

tests() {
	blood check
	blood lint connectrpc/
	blood test connectrpc/ plugins/shared/ plugins/blood/ plugins/connect/ example/
	LSAN_OPTIONS=suppressions=$root/conformance/lsan.supp blood test connectrpc/ example/ --asan
	blood test connectrpc/ example/ --ubsan
}

fuzz() { blood test connectrpc/ -k fuzz --release --seeds 0:2000; }

suite() {
	local mode
	for mode in server live-server client; do
		connectconformance --conf conformance/config.yaml --mode "${mode#live-}" -- "$1" "$mode"
	done
}

conformance() {
	blood build connectrpc.conformance.main -o target/conformance
	suite target/conformance
	blood build --asan connectrpc.conformance.main -o target/conformance-asan
	LSAN_OPTIONS=suppressions=$root/conformance/lsan.supp suite target/conformance-asan
}

# Names can clash there that don't in this workspace, and `needs` can ask for more than README.md grants.
consumer() {
	build_plugins
	local folder
	folder=$(mktemp -d)
	git clone -q "$root" "$folder/connect-blood"
	mkdir -p "$folder/app/src"
	cp -R example/proto example/buf.yaml "$folder/app"
	cp example/*_tests.blood "$folder/app/src"
	cat >"$folder/app/buf.gen.yaml" <<-END
		version: v2
		plugins:
		  - local: $root/target/protoc-gen-blood
		    out: src/generated
		    include_imports: true
		    include_wkt: true
		  - local: $root/target/protoc-gen-connect-blood
		    out: src/generated
		    include_imports: true
		    include_wkt: true
	END
	cat >"$folder/app/src/plugin_tests.blood" <<-END
		/// Plugins in other repositories build on protoc_gen.
		namespace example

		test "a plugin can be written outside connect-blood" {
		    let request = protoc_gen.plugin.CodeGeneratorRequest { parameter: "fast" }
		    assert (try protoc_gen.read_request(move request)) is .Err(_)
		}
	END
	cat >"$folder/app/package.blood" <<-END
		Package {
		    name: "example"
		    src: "src"
		    test_caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler]
		    deps: [
		        Dep { name: "connectrpc", source: .Git { url: "file://$folder/connect-blood", rev: "$(git rev-parse HEAD)", path: "connectrpc" }, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
		        Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
		        Dep { name: "protoc_gen", source: .Git { url: "file://$folder/connect-blood", rev: "$(git rev-parse HEAD)", path: "plugins/shared" }, caps: [.Process, .Stdio] }
		        Dep { name: "proto", source: .Blood, caps: [] }
		    ]
		    grants: [
		        Grant { via: ["http", "schedule"], caps: [.Clock] }
		        Grant { via: ["http", "tls"], caps: [.Fs] }
		        Grant { via: ["http", "tls.io"], caps: [.Fs, .Net] }
		    ]
		}
	END
	(cd "$folder/app" && buf generate && BLOOD_PKG_ALLOW_LOCAL=1 blood pkg lock && blood check && blood test)
}

case ${1:-all} in
all)
	generated_is_current
	tests
	fuzz
	conformance
	consumer
	;;
generate) generate ;;
test) tests ;;
fuzz) fuzz ;;
conformance) conformance ;;
consumer) consumer ;;
mutants)
	blood build mutants.main -o target/mutants
	target/mutants
	;;
*)
	sed -n '2,10p' "${BASH_SOURCE[0]}" >&2
	exit 2
	;;
esac
