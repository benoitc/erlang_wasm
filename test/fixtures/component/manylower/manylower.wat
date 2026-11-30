;; A component that lowers 40 host functions into one core module: more
;; than a map holds before it hashes its keys. wasm_component_link_SUITE
;; links it with host functions that capture a large term, which the
;; linker must not hash.
(component
  (import "test:many/host" (instance $h
    (export "f0" (func))
    (export "f1" (func))
    (export "f2" (func))
    (export "f3" (func))
    (export "f4" (func))
    (export "f5" (func))
    (export "f6" (func))
    (export "f7" (func))
    (export "f8" (func))
    (export "f9" (func))
    (export "f10" (func))
    (export "f11" (func))
    (export "f12" (func))
    (export "f13" (func))
    (export "f14" (func))
    (export "f15" (func))
    (export "f16" (func))
    (export "f17" (func))
    (export "f18" (func))
    (export "f19" (func))
    (export "f20" (func))
    (export "f21" (func))
    (export "f22" (func))
    (export "f23" (func))
    (export "f24" (func))
    (export "f25" (func))
    (export "f26" (func))
    (export "f27" (func))
    (export "f28" (func))
    (export "f29" (func))
    (export "f30" (func))
    (export "f31" (func))
    (export "f32" (func))
    (export "f33" (func))
    (export "f34" (func))
    (export "f35" (func))
    (export "f36" (func))
    (export "f37" (func))
    (export "f38" (func))
    (export "f39" (func))
  ))
  (core module $m
    (import "h" "f0" (func $f0))
    (import "h" "f1" (func $f1))
    (import "h" "f2" (func $f2))
    (import "h" "f3" (func $f3))
    (import "h" "f4" (func $f4))
    (import "h" "f5" (func $f5))
    (import "h" "f6" (func $f6))
    (import "h" "f7" (func $f7))
    (import "h" "f8" (func $f8))
    (import "h" "f9" (func $f9))
    (import "h" "f10" (func $f10))
    (import "h" "f11" (func $f11))
    (import "h" "f12" (func $f12))
    (import "h" "f13" (func $f13))
    (import "h" "f14" (func $f14))
    (import "h" "f15" (func $f15))
    (import "h" "f16" (func $f16))
    (import "h" "f17" (func $f17))
    (import "h" "f18" (func $f18))
    (import "h" "f19" (func $f19))
    (import "h" "f20" (func $f20))
    (import "h" "f21" (func $f21))
    (import "h" "f22" (func $f22))
    (import "h" "f23" (func $f23))
    (import "h" "f24" (func $f24))
    (import "h" "f25" (func $f25))
    (import "h" "f26" (func $f26))
    (import "h" "f27" (func $f27))
    (import "h" "f28" (func $f28))
    (import "h" "f29" (func $f29))
    (import "h" "f30" (func $f30))
    (import "h" "f31" (func $f31))
    (import "h" "f32" (func $f32))
    (import "h" "f33" (func $f33))
    (import "h" "f34" (func $f34))
    (import "h" "f35" (func $f35))
    (import "h" "f36" (func $f36))
    (import "h" "f37" (func $f37))
    (import "h" "f38" (func $f38))
    (import "h" "f39" (func $f39))
    (func (export "run") (result i32)
      call $f0
      call $f1
      call $f2
      call $f3
      call $f4
      call $f5
      call $f6
      call $f7
      call $f8
      call $f9
      call $f10
      call $f11
      call $f12
      call $f13
      call $f14
      call $f15
      call $f16
      call $f17
      call $f18
      call $f19
      call $f20
      call $f21
      call $f22
      call $f23
      call $f24
      call $f25
      call $f26
      call $f27
      call $f28
      call $f29
      call $f30
      call $f31
      call $f32
      call $f33
      call $f34
      call $f35
      call $f36
      call $f37
      call $f38
      call $f39
      i32.const 42)
  )
  (core func $l0 (canon lower (func $h "f0")))
  (core func $l1 (canon lower (func $h "f1")))
  (core func $l2 (canon lower (func $h "f2")))
  (core func $l3 (canon lower (func $h "f3")))
  (core func $l4 (canon lower (func $h "f4")))
  (core func $l5 (canon lower (func $h "f5")))
  (core func $l6 (canon lower (func $h "f6")))
  (core func $l7 (canon lower (func $h "f7")))
  (core func $l8 (canon lower (func $h "f8")))
  (core func $l9 (canon lower (func $h "f9")))
  (core func $l10 (canon lower (func $h "f10")))
  (core func $l11 (canon lower (func $h "f11")))
  (core func $l12 (canon lower (func $h "f12")))
  (core func $l13 (canon lower (func $h "f13")))
  (core func $l14 (canon lower (func $h "f14")))
  (core func $l15 (canon lower (func $h "f15")))
  (core func $l16 (canon lower (func $h "f16")))
  (core func $l17 (canon lower (func $h "f17")))
  (core func $l18 (canon lower (func $h "f18")))
  (core func $l19 (canon lower (func $h "f19")))
  (core func $l20 (canon lower (func $h "f20")))
  (core func $l21 (canon lower (func $h "f21")))
  (core func $l22 (canon lower (func $h "f22")))
  (core func $l23 (canon lower (func $h "f23")))
  (core func $l24 (canon lower (func $h "f24")))
  (core func $l25 (canon lower (func $h "f25")))
  (core func $l26 (canon lower (func $h "f26")))
  (core func $l27 (canon lower (func $h "f27")))
  (core func $l28 (canon lower (func $h "f28")))
  (core func $l29 (canon lower (func $h "f29")))
  (core func $l30 (canon lower (func $h "f30")))
  (core func $l31 (canon lower (func $h "f31")))
  (core func $l32 (canon lower (func $h "f32")))
  (core func $l33 (canon lower (func $h "f33")))
  (core func $l34 (canon lower (func $h "f34")))
  (core func $l35 (canon lower (func $h "f35")))
  (core func $l36 (canon lower (func $h "f36")))
  (core func $l37 (canon lower (func $h "f37")))
  (core func $l38 (canon lower (func $h "f38")))
  (core func $l39 (canon lower (func $h "f39")))
  (core instance $hi
    (export "f0" (func $l0))
    (export "f1" (func $l1))
    (export "f2" (func $l2))
    (export "f3" (func $l3))
    (export "f4" (func $l4))
    (export "f5" (func $l5))
    (export "f6" (func $l6))
    (export "f7" (func $l7))
    (export "f8" (func $l8))
    (export "f9" (func $l9))
    (export "f10" (func $l10))
    (export "f11" (func $l11))
    (export "f12" (func $l12))
    (export "f13" (func $l13))
    (export "f14" (func $l14))
    (export "f15" (func $l15))
    (export "f16" (func $l16))
    (export "f17" (func $l17))
    (export "f18" (func $l18))
    (export "f19" (func $l19))
    (export "f20" (func $l20))
    (export "f21" (func $l21))
    (export "f22" (func $l22))
    (export "f23" (func $l23))
    (export "f24" (func $l24))
    (export "f25" (func $l25))
    (export "f26" (func $l26))
    (export "f27" (func $l27))
    (export "f28" (func $l28))
    (export "f29" (func $l29))
    (export "f30" (func $l30))
    (export "f31" (func $l31))
    (export "f32" (func $l32))
    (export "f33" (func $l33))
    (export "f34" (func $l34))
    (export "f35" (func $l35))
    (export "f36" (func $l36))
    (export "f37" (func $l37))
    (export "f38" (func $l38))
    (export "f39" (func $l39))
  )
  (core instance $i (instantiate $m (with "h" (instance $hi))))
  (func (export "run") (result u32) (canon lift (core func $i "run")))
)
