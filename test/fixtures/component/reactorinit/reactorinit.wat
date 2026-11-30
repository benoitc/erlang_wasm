;; The core module of the reactorinit fixture, made a component against
;; reactorinit.wit by scripts/build-wat-component-fixtures.sh, the way a guest
;; toolchain makes a reactor one. A reactor exports `_initialize`, and
;; `wasm-tools component new` calls it from the start function of a small core
;; of its own, so it runs before the component's exports. TinyGo needs it: its
;; runtime is set up there, and every export traps until it has run.
;;
;; initialized()  how many times `_initialize' ran in this instance.
(module
  (global $runs (mut i32) (i32.const 0))
  (func (export "_initialize")
    (global.set $runs (i32.add (global.get $runs) (i32.const 1))))
  (func (export "initialized") (result i32)
    (global.get $runs)))
