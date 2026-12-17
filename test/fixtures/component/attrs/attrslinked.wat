;; As `attrs', with a second core whose `twin' is lifted, so the component is
;; built by the linker: `twin' answers primary's `get' plus 100.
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
      (i32.add (i32.mul (call $pg) (i32.const 10)) (call $sg)))
    ;; Bulk, so this is the largest core and the entry.
    (func $pad (result i32)
      (i32.add (i32.add (i32.const 1) (i32.const 2))
               (i32.add (i32.const 3) (i32.const 4)))))
  (core module $m2
    (import "primary" "get" (func $pg (result i32)))
    (func (export "twin") (result i32)
      (i32.add (call $pg) (i32.const 100))))
  (core instance $i (instantiate $m
    (with "primary" (instance (export "get" (func $pg))))
    (with "secondary" (instance (export "get" (func $sg))))))
  (core instance $j (instantiate $m2
    (with "primary" (instance (export "get" (func $pg))))))
  (func (export "sum") (result u32) (canon lift (core func $i "sum")))
  (func (export "twin") (result u32) (canon lift (core func $j "twin"))))
