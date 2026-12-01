;; Two cores whose imports choose the path, for the component image suites.
;; $Main, the entry and the larger, imports `base' from `test:choose/dep':
;; when the host gives that function, $Main alone is built (the single-core
;; path); when it does not, the link wires it from $Dep (the linked path).
;; `init' keeps 40 in $Main, so `value' answers base() + 40: 47 with a host
;; whose `base' answers 7, 140 with $Dep's. `keep' puts `base' in $Main's
;; table, which on the linked path is a reference to $Dep, built before $Main.
;; $Dep logs through a lowered component import, wired by a synthetic instance
;; of exports that comes before every real core: build order and the core
;; instance index differ by one.
(component
  (import "test:choose/log" (instance $log
    (export "log" (func (param "n" u32)))))
  (alias export $log "log" (func $log-f))
  (core module $Main
    (import "test:choose/dep" "base" (func $base (result i32)))
    (type $t (func (result i32)))
    (table 1 funcref)
    (global $kept (mut i32) (i32.const 0))
    (elem declare func $base)
    (func (export "init") (global.set $kept (i32.const 40)))
    (func (export "value") (result i32)
      (i32.add (call $base) (global.get $kept)))
    (func (export "keep") (table.set (i32.const 0) (ref.func $base)))
    (func (export "via-table") (result i32)
      (i32.add (call_indirect (type $t) (i32.const 0)) (global.get $kept)))
    ;; Weight, so that $Main is the larger core and so the entry.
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
    (with "test:choose/dep" (instance $dep))))
  (func (export "init") (canon lift (core func $main "init")))
  (func (export "value") (result u32) (canon lift (core func $main "value")))
  (func (export "keep") (canon lift (core func $main "keep")))
  (func (export "via-table") (result u32)
    (canon lift (core func $main "via-table"))))
