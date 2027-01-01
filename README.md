# connect-blood

[![release](https://img.shields.io/github/v/release/j4mesim/connect-blood.svg)](https://github.com/j4mesim/connect-blood/releases)
[![license](https://img.shields.io/github/license/j4mesim/connect-blood.svg)](LICENSE)
[![CI](https://github.com/j4mesim/connect-blood/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/j4mesim/connect-blood/actions/workflows/ci.yml?query=branch%3Amain)

[Connect](https://connectrpc.com) RPC for [Blood](https://github.com/anomalyco/blood): write a Protobuf schema, get a typed client and server that talk to any other Connect implementation, a browser or `curl`.

It does unary and streaming calls, binary Protobuf and JSON, errors with details, headers and trailers, timeouts, size limits, gzip and GET requests. For gRPC, see [grpc-blood](https://github.com/j4mesim/grpc-blood), which uses the same messages.

## Limitations

- **Pre-alpha**, like Blood itself. APIs will change, and nobody has audited it.
- **Written mostly by AI.** No person has reviewed every line.
- **Only Blood 0.0.30 and proto3 schemas** are tested, on Linux x86-64.
- For Blood 0.0.26 use `v0.9.0`; for 0.0.25 use `v0.8.0`. On 0.0.30 regenerate your messages: map-bearing messages now get `Merger` companions, and Blood 0.0.27+ requires explicit `tls.Tls` and `crypto.Crypto` layers. If a package has no `proto` dependency yet, add `Dep { name: "proto", source: .Blood, caps: [] }` and run `blood pkg lock`.
- **Both sides can't stream at once.** That needs HTTP/2, which Blood's `http` package doesn't serve apps over yet. A bidirectional method works when the client sends everything first.
- **The server speaks HTTP/1.1 only**, and a live one (`serve_live`) needs a proxy in front for TLS.
- **Request streams arrive in full** before the handler runs.
- **Some messages and enums without a package are refused.** The plugins stop with an error when the generated code that uses one has something else by that name, because Blood can't tell the two apart. Give every file a package.

Not affiliated with Blood or Connect.

## Set up

Build the two plugins that generate code:

```sh
git clone https://github.com/j4mesim/connect-blood && cd connect-blood
blood pkg fetch
blood build protoc_gen_blood.main --release -o protoc-gen-blood
blood build protoc_gen_connect.main --release -o protoc-gen-connect-blood
```

Point [buf](https://buf.build/docs/cli/) at both in `buf.gen.yaml`, then run `buf generate`. `protoc --blood_out=… --connect-blood_out=…` works too.

```yaml
version: v2
plugins:
  - local: /path/to/protoc-gen-blood
    out: src/generated
    include_imports: true
    include_wkt: true
  - local: /path/to/protoc-gen-connect-blood
    out: src/generated
    include_imports: true
    include_wkt: true
```

`protoc-gen-blood` writes each schema's messages and enums to `.pb.blood`; `protoc-gen-connect-blood` writes its services to `.connect.blood`, in the namespace `<package>.connect`. They need these in your `package.blood`:

```blood
deps: [
    Dep { name: "connectrpc", source: .Git { url: "https://github.com/j4mesim/connect-blood", tag: "v0.10.0", path: "connectrpc" }, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Dep { name: "proto", source: .Blood, caps: [] }
]
grants: [
    Grant { source: .Blood, via: ["http", "schedule"], caps: [.Clock] }
    Grant { source: .Blood, via: ["http", "tls"], caps: [.Fs] }
    Grant { source: .Blood, via: ["http", "tls.io"], caps: [.Fs, .Net] }
]
```

Then run `blood pkg lock`. [`example/`](example) is a complete package.

Blood 0.0.28 makes `tls.Tls` and `crypto.Crypto` explicit capabilities. If your own code provides a TLS or crypto layer (for example `tls.Disabled` for plaintext tests, or `tls.Unaudited`), add the matching direct `tls` or `crypto` dependency and remove the old `http -> tls` grant; a direct dependency's authority stays on its own edge.

## Server

Each service in the schema is a Blood `service` to write a layer of. The layer declares what its methods need, such as a database. Calls may run side by side, so what the layer holds must be shareable, which the compiler checks.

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
- **Timeouts.** A handler runs to completion. If the client's timeout has passed by then, the client gets `deadline_exceeded` instead of the result. Between slow steps, `call.check_deadline()?` stops early.
- **Size limit.** `max_request_bytes` (4 MiB) limits each request message and answers `resource_exhausted`. `http.Config.max_body` (1 MiB by default) applies first to the whole request body and answers a plain 413, so raise it above `max_request_bytes`, and above the whole stream for a method that takes many messages. An `http.App` holds a streaming answer up to `max_stream_bytes` (64 MiB), so the client must also read it within `http.Config.write_ms` (30 s by default).
- **Streaming.** A method that answers with a stream gets a sender instead of returning a message, and one that takes a stream gets every request message in a slice:

  ```blood
  fn watch_pets(mut call: connectrpc.ServerCall, request: pets.v1.GetPetRequest, mut out: pets.v1.connect.PetsWatchPetsSender) fails { connectrpc.Error } {
      for name in ["Rex", "Tom"] { out.send(call, pets.v1.Pet { pet_id: request.pet_id, name: name.clone() })? }
  }
  ```

  The request arrives in full before the handler runs. Under an `http.App` the client gets every answer when the handler returns; the next section sends each one at once. A failure is sent after the messages that came before it.
- **Compression.** A server reads gzip requests, and compresses messages of `compress_min_bytes` (1 KiB) or more for a client that accepts gzip. Turn that off with `std.u64.MAX`. The size limits are for messages once decompressed, and `max_stream_bytes` is also the most that the messages of one request stream may decompress to.
- **GET.** A method marked `option idempotency_level = NO_SIDE_EFFECTS;` in the schema also takes a GET, so a browser, proxy or CDN can cache its answer. The handler says for how long: `call.response_headers.append("cache-control", "max-age=60")`. Blood's HTTP server takes up to 8 KiB of URL and headers together.
- **JSON.** Every server answers `application/json` requests in JSON. Fields and enum names the schema doesn't have are ignored.

### Send streams as they are made

An `http.App` answers one call at a time and sends an answer when its handler returns. `connectrpc.serve_live` runs each call on a worker and sends each streamed message as the handler sends it. It serves a `connectrpc.LiveApp`, which is an `http.App` whose `handle` also gets the way to the client:

```blood
layer LiveSite: connectrpc.LiveApp needs { pets.v1.connect.Pets, std.sys.Clock } {
    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        let _ = pets.v1.connect.add_pets_routes(mut b, 0)?
    }

    fn handle(mut req: http.Request, mut live: connectrpc.Live) -> http.Response {
        pets.v1.connect.stream_pets(req, mut live) ?? http.Response.status(404)
    }
}

let (server, handle) = http.BoundServer.bind(http.ServerConfig { port: 8080 })?
defer handle.release()
provide { std.sys.Host, std.tasks.PoolTasks } {
    provide { Shelter, LiveSite } { connectrpc.serve_live(server, handle)? }
}
```

- **Handlers** are the same ones. They run side by side, and may block.
- **Response headers** go out with the first message. Set them before it; later ones are lost.
- **A client that reads slowly** makes `out.send` wait. Once the client has gone, `out.send` fails `canceled`, so pass that on with `?`.
- **Workers.** An open stream keeps its worker. `LiveOptions` sets how many calls run at once (`workers`, 16, and at most `http.WorkerPool.max_workers()`) and how many wait for a worker (`waiting`, 64); any more get a plain 503, which clients read as `unavailable`. Calls whose Connect timeout has already elapsed when a worker takes them return `deadline_exceeded` without running the handler.
- **Your own routes** run on the thread that serves every connection. Register one that may block with `b.add_with_plan(…, .Worker {})`.
- **Stopping.** `handle.shutdown()` makes `serve_live` return once every handler has.
- **TLS** needs a proxy in front.

A service with no method that answers with a stream has no `stream_` function: call its `serve_` function.

## Client

```blood
let client = pets.v1.connect.PetsClient { base_url: "https://api.example.com" }
let reply = client.get_pet(pets.v1.GetPetRequest { pet_id: 7 }, connectrpc.CallOptions { timeout_ms: .Some(2_000) })?
let name = reply.message.name
```

The options may be left out. `reply` also has the response's `headers` and `trailers`.

A failed call raises `connectrpc.CallFailure`: an `error` with a code, message and details, plus any response headers and trailers. When a proxy or another server answers instead, the code comes from the HTTP status.

- **Streaming.** A method that answers with a stream returns one to read and close:

  ```blood
  let pets = client.watch_pets(pets.v1.GetPetRequest { pet_id: 7 })?
  defer pets.close()
  while pets.next()? is .Some(pet) { std.sys.Stdio.eprintln(pet.name) }
  ```

  Messages arrive as the server sends them with `http.Client.Live` or `http.Client.Reactor`; `http.ClientFetch` waits for the whole answer and buffers it under `max_stream_bytes`. A method that takes a stream is given a slice, sent in one go. The server's trailers are in `pets.replies.trailers` once the stream has ended.
- **Limits.** `max_response_bytes` (4 MiB) limits each response message. `max_stream_bytes` (64 MiB) limits a whole stream as it arrives, including the framing and end frame; compressed messages may add up to more, since the client holds one at a time. Past either a call fails `resource_exhausted`.
- **Compression.** A client reads gzip answers. `CallOptions { compression: .Gzip }` compresses requests too; a server that can't read them fails the call with `unimplemented`.
- **GET.** `CallOptions { max_get_url_bytes: 4_000 }` sends a call as a GET when the schema marks the method `NO_SIDE_EFFECTS` and the URL is no longer than that. Every other call stays a POST. URLs end up in logs, so leave it off for a message that holds secrets.
- **JSON.** `CallOptions { codec: .Json }` sends and asks for JSON instead of binary Protobuf.
- **Cancelling.** Cancelling the enclosing task scope ends the call with `Canceled`.
- **No timeout.** Without `timeout_ms`, `http.ClientTimeout`'s defaults still end a stalled unary call and a call that takes a stream but answers once. A method that answers with a stream may stay quiet for as long as its server likes.

## Good to know

- An enum value named `UNKNOWN`, or `STATUS_UNKNOWN` in an enum `Status`, becomes the variant `Unknown_`, because `Unknown(i32)` holds numbers the schema doesn't list.
- Header names ending in `-bin` carry unpadded base64, which this package passes through. Write one with `std.enc.base64_str(bytes, .StandardNoPad)`, and read one with `std.enc.base64_decode_vec_with(text, .Standard, .Lenient)`, since a peer may pad it.
- `connectrpc.serve_unary` and `connectrpc.unary` work without generated code, and `connectrpc.serve_stream` and `connectrpc.open_stream` do for streams. They take and return binary message bytes.

## Work on it

```sh
bash scripts/setup.sh           # installs the pinned Blood, buf and conformance suite into target/
bash scripts/check.sh           # everything CI runs, except:
bash scripts/check.sh mutants   # adds one deliberate bug at a time and checks that a test notices
```

The checks include [Connect's conformance suite](https://github.com/connectrpc/conformance), which calls the generated client and server as another Connect implementation would.
