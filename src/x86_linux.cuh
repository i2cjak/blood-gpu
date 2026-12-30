#pragma once
// LinuxOp.a is either a syscall number or one of these process queries.
// val is the number of raw word arguments in source order for a syscall.
enum { LinuxOp=710, LinuxArgc=-1, LinuxArgv=-2, LinuxEnvp=-3, LinuxGetenv=-4 };

// Keep Writer in registers through both measurement and publication.
template<class W> D __forceinline__ void emitLinux(W&w,int nr,U count){
 if(nr>=0){
   // Linux uses r10 for argument four. syscall clobbers rcx and r11.
   switch(count){
   case 6:w.ins(0x4159);[[fallthrough]];
   case 5:w.ins(0x4158);[[fallthrough]];
   case 4:w.ins(0x415a);[[fallthrough]];
   case 3:w.byte(0x5a);[[fallthrough]];
   case 2:w.byte(0x5e);[[fallthrough]];
   case 1:w.byte(0x5f);[[fallthrough]];
   case 0:break;
   default:w.ins(0x0f0b);return;
   }
   w.byte(0xb8);w.word(nr);w.ins(0x0f0550); // push result, including raw -errno
   return;
 }
 w.ins(0x488b0425);w.word(Heap); // argc, argv[], NULL, envp[], NULL, auxv
 if(nr==LinuxArgc){w.ins(0xff30);return;}
 if(nr==LinuxArgv){w.ins(0x4883c00850);return;}
 w.ins(0x488b08488d44c810);
 if(nr==LinuxEnvp){w.byte(0x50);return;}
 // getenv(const char*): scan for an exact, nonempty name followed by '='.
 // The returned pointer aliases process storage. A miss returns null.
 w.ins(0x4889c75e); // rdi = envp cursor, rsi = key
 int next=w.n;
 w.ins(0x488b074883c708); // rax = *cursor++
 w.ins(0x4885c074);int end=w.n;w.byte(0);
 w.ins(0x4889f1); // rcx = key cursor
 int match=w.n;
 w.ins(0x8a1184d274);int equal=w.n;w.byte(0);
 w.ins(0x80fa3d74);w.byte(next-w.n-1);
 w.ins(0x381075);w.byte(next-w.n-1);
 w.ins(0x48ffc148ffc0eb);w.byte(match-w.n-1);
 w.put(equal,w.n-equal-1);
 w.ins(0x4839f174);w.byte(next-w.n-1);
 w.ins(0x80383d75);w.byte(next-w.n-1);
 w.ins(0x48ffc0);
 w.put(end,w.n-end-1);w.byte(0x50);
}
