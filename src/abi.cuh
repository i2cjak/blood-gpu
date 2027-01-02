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
// State slots 250 to 252, used only by a program that reaches std.perf.heap_allocs, heap_bytes or buffer_copies:
// allocations, buffer copies, and the bytes that were released less the address where the heap starts.
constexpr int HeapCounts=RtBss+8*250;
// State slot 240: whether the CPU has pclmulqdq: 0 not asked yet, 1 no, 2 yes.
constexpr int ClmulState=RtBss+8*240;
// State slot 254 (std uses the first 18): where the heap of the functions that C calls begins, or 0. A signal can come
// at any instruction, when r15 need not be the heap pointer, so they have a heap of their own. A handler that
// interrupts another one is deeper in the stack, and starts 16 times as far below it here.
// State slot 253: while C code of the package runs that Blood called, where the heap stood at the call. A function
// that C calls back goes on from there, see RtCBack 9. Each call keeps the value of the one around it on the stack.
// State slots 241 to 249 belong to the threads of a program that starts one with pthread_create, see ThreadSlots
// and tools/gen_process.py. Each thread has its own copy of this page and of the first heap words.
// Slot 204: how far the heap of a thread was in use when a function that C calls returned in it, the highest one, and
// slot 203: how many did. pthread_join gives back the rest.
enum ThreadSlots{ThreadLeft=RtBss+8*203,ThreadUsed=RtBss+8*204,ThreadLimit=RtBss+8*244,ThreadHeap=RtBss+8*245,ThreadDelta=RtBss+8*249};
constexpr int CallHeap=RtBss+8*253;
constexpr int BackHeap=RtBss+8*254,BackSpan=1<<20,BackBytes=17<<20;
