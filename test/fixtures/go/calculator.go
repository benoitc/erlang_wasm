// The Go fixture: the calculator world, built with Go's own toolchain by
// scripts/build-go-fixture.sh. Its exports are written by hand rather than
// generated: two s32 parameters and an s32 result are plain i32 in the
// Canonical ABI, so the build needs no module from the network. Go sets up
// its runtime in `_initialize', which the component calls from a core of its
// own when it is instantiated.
package main

//go:wasmexport add
func add(a, b int32) int32 { return a + b }

//go:wasmexport multiply
func multiply(a, b int32) int32 { return a * b }

func main() {}
