;; Two components like `choosepath', composed, for the component image
;; suite. Each nested component's entry imports `base' from an interface of
;; its own, `test:choose/dep-a' and `test:choose/dep-b': a host that gives one
;; of them builds that component on its entry core alone and the other through
;; its link, so the imports choose each child's path on its own. `init' keeps
;; 40 in the first and 50 in the second; `value-a' and `value-b' answer
;; base() plus what each kept.
(component
  (import "test:choose/log" (instance $log
    (export "log" (func (param "n" u32)))))
  (component $A
    (import "test:choose/log" (instance $log
      (export "log" (func (param "n" u32)))))
    (alias export $log "log" (func $log-f))
    (core module $Main
      (import "test:choose/dep-a" "base" (func $base (result i32)))
      (global $kept (mut i32) (i32.const 0))
      (func (export "init") (global.set $kept (i32.const 40)))
      (func (export "value") (result i32)
        (i32.add (call $base) (global.get $kept)))
      (func $pad (result i32)
        (i32.add (i32.add (i32.add (i32.const 1) (i32.const 2))
                          (i32.add (i32.const 3) (i32.const 4)))
                 (i32.add (i32.add (i32.const 5) (i32.const 6))
                          (i32.add (i32.const 7) (i32.const 8))))))
    (core module $Dep
      (import "log" "log" (func $log (param i32)))
      (func (export "base") (result i32)
        (call $log (i32.const 1))
        (i32.const 100)))
    (core func $log-c (canon lower (func $log-f)))
    (core instance $logs (export "log" (func $log-c)))
    (core instance $dep (instantiate $Dep (with "log" (instance $logs))))
    (core instance $main (instantiate $Main
      (with "test:choose/dep-a" (instance $dep))))
    (func (export "init") (canon lift (core func $main "init")))
    (func (export "value") (result u32) (canon lift (core func $main "value"))))
  (component $B
    (import "test:choose/log" (instance $log
      (export "log" (func (param "n" u32)))))
    (alias export $log "log" (func $log-f))
    (core module $Main
      (import "test:choose/dep-b" "base" (func $base (result i32)))
      (global $kept (mut i32) (i32.const 0))
      (func (export "init") (global.set $kept (i32.const 50)))
      (func (export "value") (result i32)
        (i32.add (call $base) (global.get $kept)))
      (func $pad (result i32)
        (i32.add (i32.add (i32.add (i32.const 1) (i32.const 2))
                          (i32.add (i32.const 3) (i32.const 4)))
                 (i32.add (i32.add (i32.const 5) (i32.const 6))
                          (i32.add (i32.const 7) (i32.const 8))))))
    (core module $Dep
      (import "log" "log" (func $log (param i32)))
      (func (export "base") (result i32)
        (call $log (i32.const 1))
        (i32.const 100)))
    (core func $log-c (canon lower (func $log-f)))
    (core instance $logs (export "log" (func $log-c)))
    (core instance $dep (instantiate $Dep (with "log" (instance $logs))))
    (core instance $main (instantiate $Main
      (with "test:choose/dep-b" (instance $dep))))
    (func (export "init") (canon lift (core func $main "init")))
    (func (export "value") (result u32) (canon lift (core func $main "value"))))
  (instance $a (instantiate $A (with "test:choose/log" (instance $log))))
  (instance $b (instantiate $B (with "test:choose/log" (instance $log))))
  (export "init-a" (func $a "init"))
  (export "init-b" (func $b "init"))
  (export "value-a" (func $a "value"))
  (export "value-b" (func $b "value")))
