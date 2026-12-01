# Changelog

## 0.1.0

Initial release. `openai_wasi_nn` implements the `wasi_nn` behaviour of
erlang_wasm and serves a `wasi:nn` guest from any OpenAI-compatible HTTP
endpoint: `completion` over `POST /chat/completions` (answered once, as one
`u8` tensor named `output`) and `embedding` over `POST /embeddings` (one
`fp32` tensor named `embedding`, little-endian). HTTP is hackney; `https`
verifies the peer. The endpoint and API key are configured host-side in the
`nn` grant's `backend_opts` and never reach the guest.
