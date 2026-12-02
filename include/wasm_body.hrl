%% How many functions a module defines before its bodies are kept compact.
%%
%% Above it, a module decoded from bytes keeps each function body as the bytes
%% of its expression, and an instance lowers a body from them the first time
%% it is called. At or under it, bodies are held as
%% instruction terms and an instance lowers them all when it is made. The
%% decoder and `wasm_instance' read the same number, so a body that is kept as
%% bytes is always one whose lowering is deferred.
-ifndef(WASM_BODY_HRL).
-define(WASM_BODY_HRL, true).
-define(LAZY_THRESHOLD, 256).
-endif.
