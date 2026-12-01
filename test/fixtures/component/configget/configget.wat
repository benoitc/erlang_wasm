;; The core module of the configget fixture, made a component against
;; wit/world.wit by scripts/build-wat-component-fixtures.sh. Each export calls
;; `wasi:config/store.get' and answers what came back: 0 for ok(none), 1 for
;; ok(some), 2 for an error. The host writes the result at 64, with the result
;; tag at 64 and the option tag at 68, and the string it allocates with
;; `cabi_realloc'.
;;
;; present()  get("hello")
;; missing()  get("missing")
;; init()     get("hello"), keeping where the string is and its length, at 128
;;            and 132, as initialisation code keeps what it read
;; retained() the length init kept, read from memory without a lookup
(module
  (import "wasi:config/store@0.2.0-rc.1" "get"
    (func $get (param i32 i32 i32)))
  (memory (export "memory") 1)
  (global $heap (mut i32) (i32.const 4096))
  (data (i32.const 0) "hello")
  (data (i32.const 8) "missing")
  (func (export "cabi_realloc") (param i32 i32 i32 i32) (result i32)
    (local $p i32)
    (local.set $p
      (i32.and (i32.add (global.get $heap) (i32.sub (local.get 2) (i32.const 1)))
               (i32.sub (i32.const 0) (local.get 2))))
    (global.set $heap (i32.add (local.get $p) (local.get 3)))
    (local.get $p))
  (func $lookup (param i32 i32) (result i32)
    (call $get (local.get 0) (local.get 1) (i32.const 64))
    (if (result i32) (i32.load8_u (i32.const 64))
      (then (i32.const 2))
      (else (i32.load8_u (i32.const 68)))))
  (func (export "present") (result i32)
    (call $lookup (i32.const 0) (i32.const 5)))
  (func (export "missing") (result i32)
    (call $lookup (i32.const 8) (i32.const 7)))
  (func (export "init")
    (call $get (i32.const 0) (i32.const 5) (i32.const 64))
    (if (i32.and (i32.eqz (i32.load8_u (i32.const 64)))
                 (i32.load8_u (i32.const 68)))
      (then
        (i32.store (i32.const 128) (i32.load (i32.const 72)))
        (i32.store (i32.const 132) (i32.load (i32.const 76))))))
  (func (export "retained") (result i32)
    (i32.load (i32.const 132))))
