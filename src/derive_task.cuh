#pragma once
#include "tree.cuh"

// GPU-resident @deriver(f) execution (Stage B).
// Everything in deriver.cu runs ONLY when Report.features & FeatureDeriveSlots is non-zero.

constexpr int DeriveBatchSize=16; // 16 * 4 MiB = 64 MiB fixed GPU VM heap cap, reused across rounds
constexpr int DeriveMaxSteps=8000000; // of one derive, also when its @budget asks for more
constexpr int DeriveSliceWork=100000; // of one launch, so that none holds the card for long
// What a program may spend on derives that fail, and what one that ends well may spend beyond its share.
// The share is for each round. So honest derives may be as many as the source has, while endless ones
// stop the card for no longer than both together.
constexpr int DeriveLostWork=8000000,DeriveShareWork=100000;
// Work is one for a step and one for every WorkWords words that a step fills, copies or compares.
constexpr int WorkWords=4;
constexpr int DeriveMaxCallDepth=64;
// Stands in every slot of the schema that is not filled in, with the token of its name below.
// It can be moved and copied with the record around it. Using it is an error, so a deriver never
// takes a missing fact for a zero or an empty list.
constexpr U DeriveUnknown=0xd5e11fedull<<32;
constexpr int DeriveMaxEmitDepth=32;
constexpr int DeriveMaxExprsPerFn=16384;
constexpr size_t DeriveHeapPerTask=4*1024*1024;
constexpr size_t DeriveMaxOutputBytes=64*1024*1024;
constexpr int DeriveOpNodes=256,DeriveOpOps=1024,DeriveOpNames=64;
constexpr size_t DeriveOpBytes=(size_t(DeriveOpNodes)*sizeof(Node)+size_t(DeriveOpOps)*sizeof(Op)+
 size_t(DeriveOpNames)*sizeof(Local)+size_t(DeriveOpOps+1)*sizeof(int)+size_t(DeriveOpNames)*sizeof(int)+15)&~15ull;

// A derive that fails is no error by itself: it keeps what it says here, and its functions get a body
// that only traps. The request is refused when main reaches one of them, or when it is a check.
constexpr int DeriveRefused=24; // in errors[]: what the deriver says. Any other code is a limit of ours.
struct DeriveTaskErr{
 int pos;  // source byte position of failing derive, or 0x7fffffff if ok
 int code; // error code, 0 if ok
 int work; // done so far
 int own;  // whether it broke the limit that the program set for it
 char msg[256];
};

struct DeriveVmState{
 size_t heapUsed;
 U errReg,retVal,defKeys,memo;
 int sp,fp,depth,steps,maxSteps,nextFp,phase; // phase: 0=init, 1=running, 2=counted, 3=failed
 int native[4]; // functions of std that run natively, see DeriveVm::meet
 int copies; // the run wrote to its schema, so clones of it have to be real
};

struct DeriveOpPlan{
 int opIdx;
 int needStrs,needToks;
 int at; // byte of the trait in @derive(..)
 int nodes,ops,names;
 int strOff,tokOff;
 size_t byteOff;
};

struct DeriveTask{
 int target;    // Struct/Enum Decl index
 int trait;     // Trait Decl index
 int deriverFn; // @deriver(fn) Fn Decl index
 int token;     // token index of trait name in @derive(...)
 int implSlot;  // offset from origNf for synthetic Impl Decl (ops follow at +1..+trait.ops)
 int opBase;    // offset in synthetic op arena
};

// A type of the library with derives that run a @deriver. used: the program needs them.
struct Borrowed{int decl,used;unsigned hash;};
constexpr int MaxBorrowed=512;

// The kernels of deriver.cu, for the driver in compiler.cu.
__global__ void prepareDerives(Job g,DeriveTask*tasks,int*needOrBase,bool checking);
__global__ void prepareBorrowed(Job g,const Borrowed*list,int n,DeriveTask*tasks,int*needOrBase);
__global__ void listBorrowed(Job g,Borrowed*list,int*count);
__global__ void nameBorrowed(Job g,Borrowed*list,int n,int from,int to);
__global__ void reachBorrowed(Job g,Borrowed*list,int n,int*changed);
__global__ void installDeriveDecls(Job g,const DeriveTask*tasks,int nTasks,int origNf,int names);
__global__ void markDeriverHelpers(Job g,int origNf,int*changed,int*quoteFlag,int markStdMeta);
struct Fast; // see derive_fast.cuh
constexpr size_t FastBytes=32;
__global__ void placeFast(Job g,int n,int*of,int*total);
__global__ void fillFast(Job g,int n,const int*of,Fast*fast);
__global__ void runDerivers(Job g,const DeriveTask*tasks,int nTasks,int origNf,const Fast*fast,size_t fastBytes,const int*fastOf,char*vmPool,
 DeriveTaskErr*errs,DeriveVmState*states,int*slice,int sliceWork,DeriveOpPlan*opPlans,int roundOpStart,char*opArena,int emitMode);
__global__ void reachDerives(Job g,unsigned*seen,int*queue,int*count);
