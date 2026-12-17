;; Imports that implement an interface, for wasm_component_attrs_SUITE.
;; `primary' and `secondary' both implement `test:kv/store', the second at a
;; version; `sum' answers primary's `get' times 10 plus secondary's. One core:
;; the single-core path. Build: `scripts/build-wat-component-fixtures.sh`.
(component
  (import "primary" (implements "test:kv/store")
    (instance $p (export "get" (func (result u32)))))
  (import "secondary" (implements "test:kv/store@1.0.0")
    (instance $s (export "get" (func (result u32)))))
  (core func $pg (canon lower (func $p "get")))
  (core func $sg (canon lower (func $s "get")))
  (core module $m
    (import "primary" "get" (func $pg (result i32)))
    (import "secondary" "get" (func $sg (result i32)))
    (func (export "sum") (result i32)
      (i32.add (i32.mul (call $pg) (i32.const 10)) (call $sg))))
  (core instance $i (instantiate $m
    (with "primary" (instance (export "get" (func $pg))))
    (with "secondary" (instance (export "get" (func $sg))))))
  (func (export "sum") (result u32) (canon lift (core func $i "sum"))))
