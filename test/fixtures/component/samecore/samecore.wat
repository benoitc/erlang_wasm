;; One core module built twice, for the component image suites. $C imports
;; its base from $Base, so the host never answers it and the link builds all
;; three cores: $Base, then $C twice, each with a counter of its own. `bump-1'
;; and `bump-2' answer base + their own count.
(component
  (core module $Base
    (global (export "base") i32 (i32.const 100)))
  (core instance $base (instantiate $Base))
  (core module $C
    (import "b" "base" (global $base i32))
    (global $n (mut i32) (i32.const 0))
    (func (export "bump") (result i32)
      (global.set $n (i32.add (global.get $n) (i32.const 1)))
      (i32.add (global.get $base) (global.get $n)))
    ;; Weight, so that $C is the larger core and so the entry.
    (func $pad (result i32)
      (i32.add (i32.add (i32.const 1) (i32.const 2))
               (i32.add (i32.const 3) (i32.const 4)))))
  (core instance $c1 (instantiate $C (with "b" (instance $base))))
  (core instance $c2 (instantiate $C (with "b" (instance $base))))
  (func (export "bump-1") (result u32) (canon lift (core func $c1 "bump")))
  (func (export "bump-2") (result u32) (canon lift (core func $c2 "bump"))))
