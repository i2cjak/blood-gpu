#pragma once
// LinuxOp.a is either a syscall number or one of these process queries.
// val is the number of raw word arguments in source order for a syscall.
enum { LinuxOp=710, LinuxArgc=-1, LinuxArgv=-2, LinuxEnvp=-3, LinuxGetenv=-4 };
