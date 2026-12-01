# openai_wasi_nn

A [`wasi:nn`](../docs/wasi-nn.md) backend for erlang_wasm that runs the
models of any **OpenAI-compatible HTTP endpoint**: llama.cpp's server,
Ollama, vLLM, LM Studio, erllama_server, or a hosted API. It lives in this
repository at `apps/openai_wasi_nn` and is built from the repository root
with everything else. One module, no process, no native code; HTTP is
hackney.

A WebAssembly component that imports `wasi:nn` names a model, hands over a
`u8` tensor of UTF-8 text, and gets a tensor back. The host forwards the text
to the endpoint with `POST`; the endpoint owns the models, and the API key
never leaves the host: a guest only ever sees the names you grant.

## Usage

```erlang
{ok, _} = application:ensure_all_started(openai_wasi_nn).

Grant = #{
    backend => openai_wasi_nn,
    models => [<<"chat">>, <<"embed">>],
    backend_opts => #{
        endpoint => <<"http://127.0.0.1:8080/v1">>,
        api_key => <<"sk-...">>,                    %% optional
        recv_timeout_ms => 30000,                   %% optional
        models => #{
            <<"chat">> => #{
                model => <<"qwen2.5-7b-instruct">>,
                task => completion,                 %% the default
                request_opts => #{<<"temperature">> => 0.2}
            },
            <<"embed">> => #{model => <<"bge-m3">>, task => embedding}
        }
    }
},

%% A wasi:cli command that loads `chat`, runs it on stdin, writes stdout:
{ok, #{stdout := Out, exit_code := 0}} =
    wasi_preview2:run_command(ComponentBin, <<"Once upon a time">>, #{nn => Grant}).
```

The component names the model it wants (`chat` here); the name must be in
the grant's `models` and in `backend_opts`' `models` map.

## What the guest sees

| task | input | request | output |
| --- | --- | --- | --- |
| `completion` | first tensor: `u8`, UTF-8 prompt | `POST {endpoint}/chat/completions`, `stream: false` | one `u8` tensor `output` with the reply |
| `embedding` | first tensor: `u8`, UTF-8 text | `POST {endpoint}/embeddings` | one `fp32` tensor `embedding`, little-endian |

The guest sets nothing but the text: sampling, length and any other request
field come from `request_opts`, merged under the fixed `model`, `stream` and
`messages` (or `input`) fields. A context holds no state; a guest that wants
a multi-turn conversation sends the whole transcript as the prompt. The
answer comes once: `wasi:nn` has no way to stream tokens.

The first input tensor's name and dimensions are ignored. The backend has no
`load/4`, so a guest that brings model bytes gets `unsupported-operation`.

## Options

Top level of `backend_opts`, each overridable per entry:

| key | required | default | meaning |
| --- | --- | --- | --- |
| `endpoint` | yes | | base URL, e.g. `<<"http://127.0.0.1:8080/v1">>` |
| `models` | yes | | guest-visible name to entry map |
| `api_key` | no | none | sent as `Authorization: Bearer` |
| `recv_timeout_ms` | no | `30000` | bounds connect and read |
| `request_opts` | no | `#{}` | extra fields of every request body |
| `ssl_opts` | no | `[]` | TLS options for `https` endpoints |

An entry needs `model` (the id the endpoint serves) and may set `task`
(`completion` or `embedding`), `request_opts`, and any top-level key.

`https` endpoints verify the peer against the operating system's CA store;
point `ssl_opts` at a private CA with `cacertfile` or `cacerts`.

## Errors

A guest reads a `wasi:nn` error, never a raise and never a host term:

| condition | code |
| --- | --- |
| input not one `u8` UTF-8 tensor, bad entry shape | `invalid_argument` |
| 401, 403 | `security` |
| 404, name with no entry | `not_found` |
| 413 | `too_large` |
| 400, 422 | `invalid_argument` |
| connect/read timeout | `timeout` |
| 429, 5xx, unreachable endpoint, malformed answer | `runtime_error` |

The message is the endpoint's own `error.message` when it sent one, else a
fixed text; it is at most 1024 bytes of UTF-8.

## Limits

`compute` blocks until the endpoint answers; `recv_timeout_ms` bounds it, and
WebAssembly fuel does not count it, so run long components in a worker with a
timeout. The host's tensor bound (`max_tensor_bytes`, 16 MiB by default) covers
prompts and embedding outputs; raise it in the grant for long replies.
