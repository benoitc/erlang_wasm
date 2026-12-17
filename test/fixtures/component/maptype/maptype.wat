;; The map type, for `wasm_component_map_SUITE'. A `map<string, u32>' entry
;; is a `tuple<string, u32>' at the ABI: 12 bytes, the string's pointer and
;; length, then the value at offset 8. The main core re-exports the
;; allocator's `realloc', also as `cabi_realloc', where a toolchain puts it.
;; - `echo' answers the map it is given, entry for entry
;; - `sum' adds the values of the map it is given
;; - `sum-host' asks the host's `test:map/host' `pairs' for a map and adds its
;;   values
;; - `numbers' answers a `map<u32, string>' it builds: 1 "one", 2 "two"
;; Build: `scripts/build-wat-component-fixtures.sh`.
(component
  (import "test:map/host" (instance $host
    (export "pairs" (func (result (map string u32))))))
  (core module $alloc
    (memory (export "memory") 1)
    (global $next (mut i32) (i32.const 1024))
    ;; A bump allocator: the pointer rounded up to the alignment asked for.
    (func (export "realloc") (param i32 i32 i32 i32) (result i32)
      (local $p i32)
      (local.set $p
        (i32.and
          (i32.add (global.get $next) (i32.sub (local.get 2) (i32.const 1)))
          (i32.sub (i32.const 0) (local.get 2))))
      (global.set $next (i32.add (local.get $p) (local.get 3)))
      (local.get $p)))
  (core instance $a (instantiate $alloc))
  (alias core export $a "memory" (core memory $mem))
  (alias core export $a "realloc" (core func $realloc))
  (core func $pairs
    (canon lower (func $host "pairs") (memory $mem) (realloc $realloc)))
  (core module $main
    (import "env" "memory" (memory 1))
    (import "env" "pairs" (func $pairs (param i32)))
    (import "env" "realloc"
      (func $realloc (param i32 i32 i32 i32) (result i32)))
    (export "realloc" (func $realloc))
    (export "cabi_realloc" (func $realloc))
    (data (i32.const 16) "one")
    (data (i32.const 24) "two")
    (func (export "echo") (param i32 i32) (result i32)
      (i32.store (i32.const 0) (local.get 0))
      (i32.store (i32.const 4) (local.get 1))
      (i32.const 0))
    (func $sum (param $p i32) (param $n i32) (result i32)
      (local $acc i32)
      (block $done
        (loop $next
          (br_if $done (i32.eqz (local.get $n)))
          (local.set $acc
            (i32.add (local.get $acc) (i32.load offset=8 (local.get $p))))
          (local.set $p (i32.add (local.get $p) (i32.const 12)))
          (local.set $n (i32.sub (local.get $n) (i32.const 1)))
          (br $next)))
      (local.get $acc))
    (func (export "sum") (param i32 i32) (result i32)
      (call $sum (local.get 0) (local.get 1)))
    (func (export "sum-host") (result i32)
      (call $pairs (i32.const 32))
      (call $sum (i32.load (i32.const 32)) (i32.load (i32.const 36))))
    ;; Two `tuple<u32, string>' entries at 64: the key, then the string.
    (func (export "numbers") (result i32)
      (i32.store (i32.const 64) (i32.const 1))
      (i32.store (i32.const 68) (i32.const 16))
      (i32.store (i32.const 72) (i32.const 3))
      (i32.store (i32.const 76) (i32.const 2))
      (i32.store (i32.const 80) (i32.const 24))
      (i32.store (i32.const 84) (i32.const 3))
      (i32.store (i32.const 40) (i32.const 64))
      (i32.store (i32.const 44) (i32.const 2))
      (i32.const 40)))
  (core instance $m (instantiate $main
    (with "env" (instance (export "memory" (memory $mem))
                          (export "pairs" (func $pairs))
                          (export "realloc" (func $realloc))
    (export "cabi_realloc" (func $realloc))))))
  (func (export "echo") (param "m" (map string u32)) (result (map string u32))
    (canon lift (core func $m "echo") (memory $mem) (realloc $realloc)))
  (func (export "sum") (param "m" (map string u32)) (result u32)
    (canon lift (core func $m "sum") (memory $mem) (realloc $realloc)))
  (func (export "sum-host") (result u32)
    (canon lift (core func $m "sum-host")))
  (func (export "numbers") (result (map u32 string))
    (canon lift (core func $m "numbers") (memory $mem))))
