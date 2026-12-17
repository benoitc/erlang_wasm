;; A map whose value holds a resource handle, which a map may not hold.
;; Not validated.
(component
  (type $r (resource (rep i32)))
  (type (map u32 (own $r))))
