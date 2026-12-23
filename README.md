# connect-blood

[Connect](https://connectrpc.com) RPC for [Blood](https://github.com/anomalyco/blood): write a Protobuf schema, get a typed client and server that talk to any other Connect implementation, a browser or `curl`.

> [!WARNING]
> Blood is pre-alpha, and so is this. It isn't audited, and APIs will change. Not affiliated with Blood or Connect.

| Supported | Not yet |
|---|---|
| Unary calls, binary Protobuf and JSON, errors with details, headers and trailers, timeouts, size limits | Streaming, compression, GET requests |

It works with Blood 0.0.19 and proto3 schemas.

## Set up

Build the plugin that generates code:

```sh
git clone https://github.com/j4mesim/connect-blood && cd connect-blood
blood pkg fetch
blood build connect_gen.main --release -o protoc-gen-connect-blood
```

Point [buf](https://buf.build/docs/cli/) at it in `buf.gen.yaml`, then run `buf generate`. `protoc --connect-blood_out=…` works too.

```yaml
version: v2
plugins:
  - local: /path/to/protoc-gen-connect-blood
    out: src/generated
    include_imports: true
    include_wkt: true
```

Each schema's messages go in `.pb.blood` and its services in `.connect.blood`, in the namespace `<package>.connect`. They need these in your `package.blood`:

```blood
deps: [
    Dep { name: "connectrpc", source: .Git { url: "https://github.com/j4mesim/connect-blood", tag: "v0.1.0", path: "connectrpc" }, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Dep { name: "proto", source: .Blood, caps: [] }
]
grants: [
    Grant { via: ["http", "schedule"], caps: [.Clock] }
    Grant { via: ["http", "tls"], caps: [.Fs] }
    Grant { via: ["http", "tls.io"], caps: [.Fs, .Net] }
]
```

Then run `blood pkg lock`. [`example/`](example) is a complete package.

## Server

Each service in the schema is a Blood `service` to write a layer of. The layer declares what its methods need, such as a database.

```blood
layer Shelter: pets.v1.connect.Pets {
    fn get_pet(mut call: connectrpc.ServerCall, request: pets.v1.GetPetRequest) -> pets.v1.Pet fails { connectrpc.Error } {
        if request.pet_id == 0 { fail connectrpc.Error.new(.NotFound, "no such pet") }
        pets.v1.Pet { pet_id: request.pet_id, name: "Rex" }
    }
}

layer Site: http.App needs { pets.v1.connect.Pets, std.sys.Clock } {
    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        let _ = pets.v1.connect.add_pets_routes(mut b, 0)?
    }

    fn handle(mut req: http.Request) -> http.Response {
        if http.unmatched_response(req) is .Some(res) { return res }
        pets.v1.connect.serve_pets(req) ?? http.Response.status(404)
    }
}
```

`add_pets_routes` returns the next free route id, for the next service or your own routes. `serve_pets` returns `None` for a request to anything else.

- **Metadata.** Read `call.request_headers`; write `call.response_headers` and `call.response_trailers`. Both are sent whether the handler returns or fails.
- **Timeouts.** A handler runs to completion on the server's thread. If the client's timeout has passed by then, the client gets `deadline_exceeded` instead of the result. Between slow steps, `call.check_deadline()?` stops early.
- **Size limit.** `max_request_bytes` (4 MiB) answers `resource_exhausted`. `http.Config.max_body` (1 MiB by default) applies first and answers a plain 413, so raise it above `max_request_bytes`.
- **JSON.** Every server answers `application/json` requests in JSON. Fields and enum names the schema doesn't have are ignored.

## Client

```blood
let client = pets.v1.connect.PetsClient { base_url: "https://api.example.com" }
let reply = client.get_pet(pets.v1.GetPetRequest { pet_id: 7 }, connectrpc.CallOptions { timeout_ms: .Some(2_000) })?
let name = reply.message.name
```

The options may be left out. `reply` also has the response's `headers` and `trailers`.

A failed call raises `connectrpc.CallFailure`: an `error` with a code, message and details, plus any response headers and trailers. When a proxy or another server answers instead, the code comes from the HTTP status.

- **JSON.** `CallOptions { codec: .Json }` sends and asks for JSON instead of binary Protobuf.
- **Cancelling.** Cancelling the enclosing task scope ends the call with `Canceled`.
- **No timeout.** Without `timeout_ms`, `http.ClientTimeout`'s defaults still end a stalled call.

## Good to know

- An enum value named `UNKNOWN` becomes the variant `UnknownValue`, because `Unknown(i32)` holds numbers the schema doesn't list.
- Streaming methods are left out, and a comment in the generated file names each one.
- Header names ending in `-bin` carry unpadded base64, which this package passes through. Write one with `std.enc.base64_str(bytes, .StandardNoPad)`, and read one with `std.enc.base64_decode_vec_with(text, .Standard, .Lenient)`, since a peer may pad it.
- `connectrpc.serve_unary` and `connectrpc.unary` work without generated code. They take and return binary message bytes.

## Work on it

```sh
bash scripts/setup.sh           # installs the pinned Blood, buf and conformance suite into target/
bash scripts/check.sh           # everything CI runs, except:
bash scripts/check.sh mutants   # adds one deliberate bug at a time and checks that a test notices
```

The checks include [Connect's conformance suite](https://github.com/connectrpc/conformance), which calls the generated client and server as another Connect implementation would.
