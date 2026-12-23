# connect-blood

[Connect](https://connectrpc.com) RPC for [Blood](https://github.com/anomalyco/blood): write a Protobuf schema, get a typed client and server that talk to any other Connect implementation, a browser or `curl`.

> [!WARNING]
> Blood is pre-alpha, and so is this. It isn't audited, and APIs will change. Not affiliated with Blood or Connect.

| Supported | Not yet |
|---|---|
| Unary and streaming calls, binary Protobuf and JSON, errors with details, headers and trailers, timeouts, size limits | Compression, GET requests, both sides streaming at once |

It works with Blood 0.0.19 and proto3 schemas.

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
    Dep { name: "connectrpc", source: .Git { url: "https://github.com/j4mesim/connect-blood", tag: "v0.3.0", path: "connectrpc" }, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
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
- **Size limit.** `max_request_bytes` (4 MiB) limits each request message and answers `resource_exhausted`. `http.Config.max_body` (1 MiB by default) applies first to the whole request body and answers a plain 413, so raise it above `max_request_bytes`, and above the whole stream for a method that takes many messages. A streaming answer is held up to `max_stream_bytes` (64 MiB), so the client must also read it within `http.Config.write_ms` (30 s by default).
- **Streaming.** A method that answers with a stream gets a sender instead of returning a message, and one that takes a stream gets every request message in a slice:

  ```blood
  fn watch_pets(mut call: connectrpc.ServerCall, request: pets.v1.GetPetRequest, mut out: pets.v1.connect.PetsWatchPetsSender) fails { connectrpc.Error } {
      for name in ["Rex", "Tom"] { out.send(pets.v1.Pet { pet_id: request.pet_id, name: name.clone() })? }
  }
  ```

  The request arrives in full before the handler runs, and by default the client gets every answer when the handler returns. `max_stream_bytes` (64 MiB) limits what is held until then. A failure is sent after the messages that came before it.
- **Live streaming.** To send each message as the handler sends it, use the `http.Exchange` layer generated for a schema file with server-streaming methods. The layer is named `Live` plus the file's name (`pets.proto` gives `LivePets`), and `run_live_pets` runs a server with it:

  ```blood
  let (server, handle) = http.BoundServer.bind(http.ServerConfig {})?
  defer handle.release()
  provide { std.sys.Host, http.DnsLookup, std.tasks.PoolTasks, http.Ticker.None, http.SseHub.None, http.WorkerLane.None, http.PipeLane.None } {
      provide { Shelter, Till } {
          pets.v1.connect.run_live_pets(server, handle, connectrpc.ServerOptions {}, 4u64)?
      }
  }
  ```

  The handler is the same one as above. `run_live_pets` starts `4` handler workers (the last argument) and runs up to that many live streams at once; later calls queue up to eight and then get 503. Unary and client-streaming methods in the same file still work. `max_stream_bytes` limits each live response. The HTTP response headers are sent before the handler starts, so headers added to `call.response_headers` are not sent in live mode; trailers in `call.response_trailers` and errors are sent in the end frame. The `http.App` `serve_pets` path above still buffers the whole answer until the handler returns.
- **JSON.** Every server answers `application/json` requests in JSON. Fields and enum names the schema doesn't have are ignored.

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
- **Limits.** `max_response_bytes` (4 MiB) limits each response message. `max_stream_bytes` (64 MiB) limits a whole stream, including the framing and end frame. Past either a call fails `resource_exhausted`.
- **JSON.** `CallOptions { codec: .Json }` sends and asks for JSON instead of binary Protobuf.
- **Cancelling.** Cancelling the enclosing task scope ends the call with `Canceled`.
- **No timeout.** Without `timeout_ms`, `http.ClientTimeout`'s defaults still end a stalled unary call and a call that takes a stream but answers once. A method that answers with a stream may stay quiet for as long as its server likes.

## Good to know

- An enum value named `UNKNOWN` becomes the variant `UnknownValue`, because `Unknown(i32)` holds numbers the schema doesn't list.
- Both sides of a call can't stream at once: that needs HTTP/2, which Blood's `http` package doesn't serve apps over yet. A bidirectional method works when the client sends everything first.
- Header names ending in `-bin` carry unpadded base64, which this package passes through. Write one with `std.enc.base64_str(bytes, .StandardNoPad)`, and read one with `std.enc.base64_decode_vec_with(text, .Standard, .Lenient)`, since a peer may pad it.
- `connectrpc.serve_unary` and `connectrpc.unary` work without generated code, and `connectrpc.serve_stream` and `connectrpc.open_stream` do for streams. They take and return binary message bytes.

## Work on it

```sh
bash scripts/setup.sh           # installs the pinned Blood, buf and conformance suite into target/
bash scripts/check.sh           # everything CI runs, except:
bash scripts/check.sh mutants   # adds one deliberate bug at a time and checks that a test notices
```

The checks include [Connect's conformance suite](https://github.com/connectrpc/conformance), which calls the generated client and server as another Connect implementation would.
