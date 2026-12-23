# connect-blood

- `connectrpc/` is the library that generated code calls; `connectrpc/json/` converts messages between JSON and wire bytes, using tables from the generated file.
- `plugins/shared/` is `protoc_gen`, what the two protoc plugins share: the plugin protocol and schema naming.
- `plugins/blood/` is `protoc-gen-blood`, which uses Blood's own `proto.gen` to write a schema's messages and enums (`.pb.blood`).
- `plugins/connect/` is `protoc-gen-connect-blood`, which writes a schema's Connect services (`.connect.blood`) over those messages.
- `example/` and `conformance/` compile and run the generated code. `generated/` folders are output: change `plugins/`, then run `bash scripts/check.sh generate`.
- Only depend on released Blood (`source: .Blood`), never on its development branch. Why: that is what users have.
- A new behaviour gets a test, and a line in `mutants/` that breaks it. Why: a check no test notices can be lost silently.
- A new protocol feature is switched on in `conformance/config.yaml`. Why: the suite runs only what is listed there.
- Verify with `bash scripts/check.sh`, and `bash scripts/check.sh mutants` on a clean checkout, as it edits files in place.
- A new limitation goes in the README's `## Limitations`, near the top, as one short bullet. Why: readers decide by it, so it mustn't be buried.
