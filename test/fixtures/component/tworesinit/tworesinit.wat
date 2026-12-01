;; A component defining two resource types, for the component image suites.
;; `init' makes one of each and keeps their handles; `held-a' and `held-b'
;; answer them, and `rep-a' and `rep-b' read a handle's representation as
;; that type. A handle of one type read as the other traps, before an image
;; is taken and after one is restored.
(component
  (type $a (resource (rep i32)))
  (type $b (resource (rep i32)))
  (core func $new-a (canon resource.new $a))
  (core func $new-b (canon resource.new $b))
  (core func $rep-a (canon resource.rep $a))
  (core func $rep-b (canon resource.rep $b))
  (core module $m
    (import "" "new-a" (func $new-a (param i32) (result i32)))
    (import "" "new-b" (func $new-b (param i32) (result i32)))
    (import "" "rep-a" (func $rep-a (param i32) (result i32)))
    (import "" "rep-b" (func $rep-b (param i32) (result i32)))
    (global $ha (mut i32) (i32.const 0))
    (global $hb (mut i32) (i32.const 0))
    (func (export "init")
      (global.set $ha (call $new-a (i32.const 10)))
      (global.set $hb (call $new-b (i32.const 20))))
    (func (export "held-a") (result i32) (global.get $ha))
    (func (export "held-b") (result i32) (global.get $hb))
    (func (export "rep-a") (param i32) (result i32) (call $rep-a (local.get 0)))
    (func (export "rep-b") (param i32) (result i32) (call $rep-b (local.get 0))))
  (core instance $i (instantiate $m (with "" (instance
    (export "new-a" (func $new-a)) (export "new-b" (func $new-b))
    (export "rep-a" (func $rep-a)) (export "rep-b" (func $rep-b))))))
  (func (export "init") (canon lift (core func $i "init")))
  (func (export "held-a") (result u32) (canon lift (core func $i "held-a")))
  (func (export "held-b") (result u32) (canon lift (core func $i "held-b")))
  (func (export "rep-a") (param "h" u32) (result u32)
    (canon lift (core func $i "rep-a")))
  (func (export "rep-b") (param "h" u32) (result u32)
    (canon lift (core func $i "rep-b"))))
