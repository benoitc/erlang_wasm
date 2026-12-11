/* The engine's bytecode: what `wasm_vm_lower' writes and `wasm_vm.c' runs.
 *
 * A function is a stream of 32-bit words. Each instruction is an opcode word
 * followed by its operands, one word each. The operand kinds are what the
 * loader checks before anything runs (`wasm_vm.c', `verify_func'):
 *
 *   R  a register: an index into the function's frame, below its frame size
 *   B  a call's base: the register its arguments start at, at most the frame
 *      size, since a call that passes and answers nothing may name the
 *      frame's end; its arguments and results are checked against the frame
 *      with the callee's arity
 *   I  a 32-bit immediate, any value
 *   T  a branch target: the word offset, within the function, of the first
 *      word of an instruction in the same function; ahead of the branch, but
 *      at or behind it for BR_BACK and BR_IF_BACK, the only branches that
 *      charge fuel and count toward the timeslice
 *   W  the weight of a back-edge, counted toward the timeslice; at least 1
 *   F  a function index, below the module's function count
 *   G  a global index, below the module's global count
 *
 * Registers are WebAssembly's locals followed by its operand stack: local i is
 * register i, and the operand at stack height h is register `nlocals + h'.
 * A value is held as its bits: an i32 or an f32 zero-extended in its 64-bit
 * register, an i64 or an f64 as is.
 *
 * A call names the register where its arguments start. The callee's frame
 * starts there, so its parameters are already in place, and its results end
 * there too, where the caller's operand stack expects them.
 *
 * Three more kinds name something besides the function:
 *
 *   L  a branch table: a count n, then n + 1 targets, each a T ahead of the
 *      instruction; the last is the default
 *   Y  a type index, below the module's type count
 *   V  a table view index, below the module's view count, or VM_NO_VIEW
 *
 * The list is an X-macro so the opcode numbers, their operand kinds and the
 * dispatch table cannot disagree. `wasm_vm_lower' writes the same numbers;
 * `wasm_vm_SUITE' checks its table is this one. */
#ifndef WASM_VM_H
#define WASM_VM_H

#include <erl_nif.h>

#define WASM_VM_ABI 1
#define WASM_VM_MAGIC 0x314D5657u /* "WVM1", little-endian */

/* Bounds the loader enforces on a module, whatever the bytes say. */
#define VM_MAX_FRAME 65535u
#define VM_MAX_FUNCS (1u << 20)
#define VM_MAX_GLOBALS (1u << 20)
#define VM_MAX_TYPES (1u << 20)
#define VM_MAX_VIEWS (1u << 16)
#define VM_MAX_SLOTS (1u << 24)
#define VM_MAX_CODE (1u << 28)        /* words */
#define VM_MAX_VALUES (8u << 20)      /* registers of all frames, 64 MiB */
#define VM_MAX_FRAMES (1u << 22)      /* callers of a run, 64 MiB of frames */

/* A table view's empty slot, and a call through no view. */
#define VM_NULL_SLOT 0xFFFFFFFFu
#define VM_NO_VIEW 0xFFFFFFFFu

#define VM_FBIN(X, w)                                                        \
    X(F##w##_ADD, "RRR") X(F##w##_SUB, "RRR") X(F##w##_MUL, "RRR")           \
    X(F##w##_DIV, "RRR") X(F##w##_MIN, "RRR") X(F##w##_MAX, "RRR")           \
    X(F##w##_COPYSIGN, "RRR")                                                \
    X(F##w##_EQ, "RRR") X(F##w##_NE, "RRR") X(F##w##_LT, "RRR")              \
    X(F##w##_GT, "RRR") X(F##w##_LE, "RRR") X(F##w##_GE, "RRR")
#define VM_FUN(X, w)                                                         \
    X(F##w##_ABS, "RR") X(F##w##_NEG, "RR") X(F##w##_CEIL, "RR")             \
    X(F##w##_FLOOR, "RR") X(F##w##_TRUNC, "RR") X(F##w##_NEAREST, "RR")      \
    X(F##w##_SQRT, "RR")

#define VM_OPS(X)                                                            \
    X(UNREACHABLE, "")                                                       \
    X(CONST32, "RI")                                                         \
    X(CONST64, "RII")                                                        \
    X(MOV, "RR")                                                             \
    X(I32_ADD, "RRR") X(I32_SUB, "RRR") X(I32_MUL, "RRR")                    \
    X(I32_DIV_S, "RRR") X(I32_DIV_U, "RRR")                                  \
    X(I32_REM_S, "RRR") X(I32_REM_U, "RRR")                                  \
    X(I32_AND, "RRR") X(I32_OR, "RRR") X(I32_XOR, "RRR")                     \
    X(I32_SHL, "RRR") X(I32_SHR_S, "RRR") X(I32_SHR_U, "RRR")                \
    X(I32_ROTL, "RRR") X(I32_ROTR, "RRR")                                    \
    X(I32_EQ, "RRR") X(I32_NE, "RRR")                                        \
    X(I32_LT_S, "RRR") X(I32_LT_U, "RRR") X(I32_GT_S, "RRR")                 \
    X(I32_GT_U, "RRR") X(I32_LE_S, "RRR") X(I32_LE_U, "RRR")                 \
    X(I32_GE_S, "RRR") X(I32_GE_U, "RRR")                                    \
    X(I64_ADD, "RRR") X(I64_SUB, "RRR") X(I64_MUL, "RRR")                    \
    X(I64_DIV_S, "RRR") X(I64_DIV_U, "RRR")                                  \
    X(I64_REM_S, "RRR") X(I64_REM_U, "RRR")                                  \
    X(I64_AND, "RRR") X(I64_OR, "RRR") X(I64_XOR, "RRR")                     \
    X(I64_SHL, "RRR") X(I64_SHR_S, "RRR") X(I64_SHR_U, "RRR")                \
    X(I64_ROTL, "RRR") X(I64_ROTR, "RRR")                                    \
    X(I64_EQ, "RRR") X(I64_NE, "RRR")                                        \
    X(I64_LT_S, "RRR") X(I64_LT_U, "RRR") X(I64_GT_S, "RRR")                 \
    X(I64_GT_U, "RRR") X(I64_LE_S, "RRR") X(I64_LE_U, "RRR")                 \
    X(I64_GE_S, "RRR") X(I64_GE_U, "RRR")                                    \
    X(I32_EQZ, "RR") X(I32_CLZ, "RR") X(I32_CTZ, "RR") X(I32_POPCNT, "RR")  \
    X(I64_EQZ, "RR") X(I64_CLZ, "RR") X(I64_CTZ, "RR") X(I64_POPCNT, "RR")  \
    X(I32_WRAP_I64, "RR") X(I64_EXTEND_I32_S, "RR")                          \
    X(I64_EXTEND_I32_U, "RR")                                                \
    X(I32_EXTEND8_S, "RR") X(I32_EXTEND16_S, "RR")                           \
    X(I64_EXTEND8_S, "RR") X(I64_EXTEND16_S, "RR") X(I64_EXTEND32_S, "RR")   \
    X(SELECT, "RRRR")                                                        \
    X(GLOBAL_GET, "RG") X(GLOBAL_SET, "GR")                                  \
    X(I32_LOAD, "RRI") X(I64_LOAD, "RRI")                                    \
    X(I32_LOAD8_S, "RRI") X(I32_LOAD8_U, "RRI")                              \
    X(I32_LOAD16_S, "RRI") X(I32_LOAD16_U, "RRI")                            \
    X(I64_LOAD8_S, "RRI") X(I64_LOAD8_U, "RRI")                              \
    X(I64_LOAD16_S, "RRI") X(I64_LOAD16_U, "RRI")                            \
    X(I64_LOAD32_S, "RRI") X(I64_LOAD32_U, "RRI")                            \
    X(I32_STORE, "RRI") X(I64_STORE, "RRI")                                  \
    X(I32_STORE8, "RRI") X(I32_STORE16, "RRI")                               \
    X(I64_STORE8, "RRI") X(I64_STORE16, "RRI") X(I64_STORE32, "RRI")         \
    X(MEMORY_SIZE, "R")                                                      \
    VM_FBIN(X, 32) VM_FBIN(X, 64) VM_FUN(X, 32) VM_FUN(X, 64)                \
    X(I32_TRUNC_F32_S, "RR") X(I32_TRUNC_F32_U, "RR")                        \
    X(I32_TRUNC_F64_S, "RR") X(I32_TRUNC_F64_U, "RR")                        \
    X(I64_TRUNC_F32_S, "RR") X(I64_TRUNC_F32_U, "RR")                        \
    X(I64_TRUNC_F64_S, "RR") X(I64_TRUNC_F64_U, "RR")                        \
    X(I32_TRUNC_SAT_F32_S, "RR") X(I32_TRUNC_SAT_F32_U, "RR")                \
    X(I32_TRUNC_SAT_F64_S, "RR") X(I32_TRUNC_SAT_F64_U, "RR")                \
    X(I64_TRUNC_SAT_F32_S, "RR") X(I64_TRUNC_SAT_F32_U, "RR")                \
    X(I64_TRUNC_SAT_F64_S, "RR") X(I64_TRUNC_SAT_F64_U, "RR")                \
    X(F32_CONVERT_I32_S, "RR") X(F32_CONVERT_I32_U, "RR")                    \
    X(F32_CONVERT_I64_S, "RR") X(F32_CONVERT_I64_U, "RR")                    \
    X(F64_CONVERT_I32_S, "RR") X(F64_CONVERT_I32_U, "RR")                    \
    X(F64_CONVERT_I64_S, "RR") X(F64_CONVERT_I64_U, "RR")                    \
    X(F32_DEMOTE_F64, "RR") X(F64_PROMOTE_F32, "RR")                         \
    X(MEMORY_GROW, "RR") X(MEMORY_FILL, "RRR") X(MEMORY_COPY, "RRR")         \
    X(BR, "T") X(BR_BACK, "TW")                                              \
    X(BR_IF, "RT") X(BR_IF_BACK, "RTW") X(BR_UNLESS, "RT")                   \
    X(BR_TABLE, "RL")                                                        \
    X(CALL, "FB") X(CALL_INDIRECT, "RYIVB")                                  \
    X(RETURN_CALL, "FB") X(RETURN_CALL_INDIRECT, "RYIVB")                    \
    X(RETURN, "")

#define VM_ENUM(name, kinds) OP_##name,
enum { VM_OPS(VM_ENUM) OP_COUNT };
#undef VM_ENUM

/* A function the engine runs, or one it hands back to Erlang. */
enum { VM_FN_NATIVE = 0, VM_FN_EXTERNAL = 1 };

int wasm_vm_on_load(ErlNifEnv *env);

ERL_NIF_TERM wasm_vm_abi(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]);
ERL_NIF_TERM wasm_vm_load(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]);
ERL_NIF_TERM wasm_vm_start(ErlNifEnv *env, int argc,
                           const ERL_NIF_TERM argv[]);
ERL_NIF_TERM wasm_vm_resume(ErlNifEnv *env, int argc,
                            const ERL_NIF_TERM argv[]);
ERL_NIF_TERM wasm_vm_release(ErlNifEnv *env, int argc,
                             const ERL_NIF_TERM argv[]);
ERL_NIF_TERM wasm_vm_ops(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]);

#endif
