// The TinyGo fixture: the calculator world, built by
// scripts/build-tinygo-fixture.sh. Its exports are written by hand rather than
// generated: two s32 parameters and an s32 result are plain i32 in the
// Canonical ABI. TinyGo wraps each one in a check that `_initialize` has run,
// and traps when it has not.
package main

//go:wasmexport add
func add(a, b int32) int32 { return a + b }

//go:wasmexport multiply
func multiply(a, b int32) int32 { return a * b }

func main() {}
