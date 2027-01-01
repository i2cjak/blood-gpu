#pragma once
#include "numeric.cuh"
enum AbiOp {
 CallSlot=720, // args..., record -> result. a includes record, val is code slot.
 RetError,     // error pointer -> return (rax=0, rdx=error)
 RetOk,        // value -> return (rax=value, rdx=0)
 PushError,    // immediately after call: push rdx
 SetField,     // record, value -> nothing. a is field index.
 SetIndex,     // record, index, value -> nothing
 Copy,         // record -> shallow copy
 Convert,      // word -> word. a=source type, val=destination type
 CallLocal=770, // a = IR position of cleanup entry, shares caller frame
 RetLocal,      // balanced cleanup body -> resume at call site
 Uncaught,      // error type name string -> stderr and exit(1)
 Fill=790,     // word -> array record of a copies of it
 Forward=792,  // entry of an operation that `..` hands on, never reached from above. Its last argument, the provider,
               // becomes field val>>32 of the state in field a of that, and operation (unsigned)val of it goes on
 Check=791      // bool -> nothing. Traps when false. a: 0 assert, 1 requires, 2 ensures
};
constexpr int Base=0x400000,Heap=0x10000000,HeapBytes=64<<20,InitStub=832,Header=1024;
constexpr int RtBss=Heap-4096; // zeroed page of the runtime: state slots, thread block, root block
// State slot 254 (std uses the first 18): where the heap of the functions that C calls begins, or 0. A signal can come
// at any instruction, when r15 need not be the heap pointer, so they have a heap of their own. A handler that
// interrupts another one is deeper in the stack, and starts 16 times as far below it here.
constexpr int BackHeap=RtBss+8*254,BackSpan=1<<20,BackBytes=17<<20;
