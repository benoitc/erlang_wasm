;; An import with an `external-id', which the runtime reports and does not
;; act on: `now' answers the host's `clock' `now'.
(component
  (import "clock" (external-id "vendor-clock-1")
    (instance $c (export "now" (func (result u64)))))
  (core func $now (canon lower (func $c "now")))
  (core module $m
    (import "clock" "now" (func $now (result i64)))
    (func (export "now") (result i64) (call $now)))
  (core instance $i (instantiate $m
    (with "clock" (instance (export "now" (func $now))))))
  (func (export "now") (result u64) (canon lift (core func $i "now"))))
