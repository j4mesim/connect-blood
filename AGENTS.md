# connect-blood

- `connectrpc/` is the library that generated code calls; `connectrpc/json/` converts messages between JSON and wire bytes, using tables from the generated file.
- `plugin/` is `protoc-gen-connect-blood`. Blood's own `proto.gen` parses descriptors and writes `.pb.blood`; the plugin adds `.connect.blood`.
- `example/` and `conformance/` compile and run the generated code. `generated/` folders are output: change `plugin/`, then run `bash scripts/check.sh generate`.
- Only depend on released Blood (`source: .Blood`), never on its development branch. Why: that is what users have.
- A new behaviour gets a test, and a line in `mutants/` that breaks it. Why: a check no test notices can be lost silently.
- A new protocol feature is switched on in `conformance/config.yaml`. Why: the suite runs only what is listed there.
- Verify with `bash scripts/check.sh`, and `bash scripts/check.sh mutants` on a clean checkout, as it edits files in place.
