#pragma once
// The C code of a package, on the host: compiled by clang, linked by ld to a fixed address, and added to the program
// as segments of their own. ld resolves everything inside the C code, so an address is either right or an error of ld.
// Nothing here runs for a request without a package.blood that names c_sources.
#include <elf.h>
#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#include <string>
#include <vector>
#include <fstream>
#include <sstream>
#include <iostream>
#include <filesystem>
#include <unistd.h>
extern char**environ;
// What a compiler calls on its own, for a loop or for the copy of a struct. Weak, so a definition of the package counts.
static const char supportC[]=R"(typedef __SIZE_TYPE__ Z;typedef unsigned char B;
#define W __attribute__((weak))
W void*memcpy(void*d,const void*s,Z n){B*a=d;const B*b=s;while(n--)*a++=*b++;return d;}
W void*memmove(void*d,const void*s,Z n){B*a=d;const B*b=s;if((Z)a-(Z)b>=n)while(n--)*a++=*b++;else while(n--)a[n]=b[n];return d;}
W void*memset(void*d,int c,Z n){B*a=d;while(n--)*a++=(B)c;return d;}
W int memcmp(const void*x,const void*y,Z n){const B*a=x,*b=y;for(;n;n--,a++,b++)if(*a!=*b)return *a-*b;return 0;}
W int bcmp(const void*x,const void*y,Z n){return memcmp(x,y,n);}
W Z strlen(const char*s){Z n=0;while(s[n])n++;return n;}
)";
struct CLink{
 static constexpr U At=0x40000000; // above the heap of an image, and low enough for 32-bit addresses
 // The C files of one package, with the flags and folders of its manifest.
 struct Unit{std::string dir;std::vector<std::string>sources,flags,includes;};
 std::vector<Unit> units;
 std::vector<std::string> libs,linker;
 std::string elf,error;
 std::vector<std::pair<std::string,U>> symbols;
 // package.blood: the lists in `common: Link {..}` and `linux: Link {..}` of its Ffi.
 void manifest(const std::string&path){
 Unit u;u.dir=std::filesystem::absolute(path).parent_path();std::vector<std::string>needs,links;
 std::ifstream in(path);std::stringstream all;all<<in.rdbuf();const std::string s=all.str();
 std::vector<std::string>open;std::string word,label,list;bool taken=false;
 for(size_t i=0;i<s.size();i++){
 char c=s[i];
 if(c=='/'&&i+1<s.size()&&s[i+1]=='/'){while(i<s.size()&&s[i]!='\n')i++;continue;}
 if(c=='"'){
 std::string v;for(i++;i<s.size()&&s[i]!='"';i++){if(s[i]=='\\'&&i+1<s.size())i++;v+=s[i];}
 if(taken&&!list.empty()){
 if(list=="c_sources")u.sources.push_back(v);else if(list=="c_flags")u.flags.push_back(v);else if(list=="include_dirs")u.includes.push_back(v);
 else if(list=="libs"){if(v.rfind("optional=",0))needs.push_back(v);}else if(list=="ld_flags"||list=="frameworks")links.push_back(v);}
 continue;}
 if(isalnum((unsigned char)c)||c=='_'){word+=c;continue;}
 if(c==':'){label=word;word="";}
 else if(c=='{'){open.push_back(word=="Link"?label:"");taken=!open.back().compare("common")||!open.back().compare("linux");word="";}
 else if(c=='}'){if(!open.empty())open.pop_back();taken=!open.empty()&&(open.back()=="common"||open.back()=="linux");word="";}
 else if(c=='['){list=label;word="";}
 else if(c==']'){list="";word="";}
 else if(!isspace((unsigned char)c))word="";
 else if(!word.empty()&&i+1<s.size()){size_t q=i;while(q<s.size()&&isspace((unsigned char)s[q]))q++;if(q>=s.size()||(s[q]!='{'&&s[q]!=':'))word="";}}
 // A package without C files of its own only names a library: its symbols are then refused where they are used.
 if(u.sources.empty())return;
 units.push_back(u);libs.insert(libs.end(),needs.begin(),needs.end());linker.insert(linker.end(),links.begin(),links.end());}
 static int run(const std::vector<std::string>&args,const std::string&log,pid_t&child){
 std::vector<char*>argv;for(auto&a:args)argv.push_back(const_cast<char*>(a.c_str()));argv.push_back(nullptr);
 posix_spawn_file_actions_t to;posix_spawn_file_actions_init(&to);
 posix_spawn_file_actions_addopen(&to,0,"/dev/null",O_RDONLY,0);
 posix_spawn_file_actions_addopen(&to,1,log.c_str(),O_WRONLY|O_CREAT|O_TRUNC,0600);posix_spawn_file_actions_adddup2(&to,1,2);
 int e=posix_spawnp(&child,argv[0],&to,nullptr,argv.data(),environ);posix_spawn_file_actions_destroy(&to);return e;}
 static bool ended(pid_t child){int got=0;while(waitpid(child,&got,0)<0)if(errno!=EINTR)return false;return WIFEXITED(got)&&!WEXITSTATUS(got);}
 static std::string text(const std::string&path){std::ifstream in(path,std::ios::binary);std::stringstream s;s<<in.rdbuf();return s.str();}
 bool bad(const std::string&why){error="native link failed: "+why;while(!error.empty()&&error.back()=='\n')error.pop_back();return false;}
 // Compiles and links. False with a message in error.
 bool build(){
 if(!libs.empty())return bad("the library "+libs[0]+" cannot be linked, a program is a static image");
 if(!linker.empty())return bad("the linker flag "+linker[0]+" is not supported");
 std::string base=std::filesystem::temp_directory_path()/"blood-gpu-c-XXXXXX";
 if(!mkdtemp(base.data()))return bad("no temporary directory");
 bool fine=make(base);std::error_code gone;std::filesystem::remove_all(base,gone);return fine;}
 bool make(const std::string&base){
 struct File{const Unit*of;std::string path;};std::vector<File>files;
 for(auto&u:units)for(auto&f:u.sources)files.push_back({&u,(std::filesystem::path(u.dir)/f).string()});
 const size_t n=files.size();std::vector<std::string>objects(n),logs(n);std::string first;
 const std::string support=base+"/support";pid_t helper=0;
 {std::ofstream(support+".c")<<supportC;}
 if(run({"clang","-O2","-fPIC","-ffreestanding","-fno-builtin","-fno-stack-protector","-c","-o",support+".o",support+".c"},support+".log",helper))return bad("clang does not start");
 // At most eight compilers at once.
 for(size_t from=0;from<n;from+=8){
 std::vector<pid_t>child(n,0);
 for(size_t j=from;j<n&&j<from+8;j++){
 objects[j]=base+"/"+std::to_string(j)+".o";logs[j]=objects[j]+".log";
 const Unit&u=*files[j].of;bool level=false;for(auto&f:u.flags)level|=!f.rfind("-O",0);
 if(!std::filesystem::exists(files[j].path)){if(first.empty())first=files[j].path+": a native input is missing";continue;}
 std::vector<std::string>a{"clang"};if(!level)a.push_back("-O3");
 a.insert(a.end(),u.flags.begin(),u.flags.end());
 for(auto&i:u.includes)a.push_back("-I"+(std::filesystem::path(u.dir)/i).string());
 // No stack protector: it reads thread-local data, which an image without libc does not have.
 for(const char*f:{"-fPIC","-fno-stack-protector","-c","-o"})a.push_back(f);
 a.push_back(objects[j]);a.push_back(files[j].path);
 if(run(a,logs[j],child[j])){child[j]=0;if(first.empty())first="clang does not start";}}
 for(size_t j=from;j<n&&j<from+8;j++)if(child[j]&&!ended(child[j])&&first.empty())first=files[j].path+": clang failed\n"+text(logs[j]);}
 if(!ended(helper)&&first.empty())first="clang failed\n"+text(support+".log");
 if(!first.empty())return bad(first);
 const std::string out=base+"/c",log=base+"/ld.log";char at[40];snprintf(at,sizeof at,"-Ttext-segment=0x%llx",At);
 std::vector<std::string>a{"ld","-static","-nostdlib","-z","noexecstack","-z","norelro","--build-id=none","--no-undefined",at,"-e","0","-o",out};
 a.insert(a.end(),objects.begin(),objects.end());a.push_back(support+".o");
 pid_t child;if(run(a,log,child))return bad("ld does not start");
 if(!ended(child))return bad(text(log));
 elf=text(out);return read();}
 template<class T> const T*look(U at,U count=1)const{return at<=elf.size()&&count<=(elf.size()-at)/sizeof(T)?reinterpret_cast<const T*>(elf.data()+at):nullptr;}
 std::vector<Elf64_Phdr>segments;
 // Takes the symbols, and refuses what would need something at the start of a program that an image does not do.
 bool read(){
 auto*e=look<Elf64_Ehdr>(0);if(!e||memcmp(e->e_ident,ELFMAG,SELFMAG)||e->e_machine!=EM_X86_64)return bad("ld gave no x86-64 image");
 auto*p=look<Elf64_Phdr>(e->e_phoff,e->e_phnum);auto*s=look<Elf64_Shdr>(e->e_shoff,e->e_shnum);if(!p||!s)return bad("ld gave a broken image");
 bool local=false;
 for(int j=0;j<e->e_phnum;j++){
 local|=p[j].p_type==PT_TLS;
 if(p[j].p_type==PT_INTERP||p[j].p_type==PT_DYNAMIC)return bad("the C code needs a dynamic linker");
 if(p[j].p_type!=PT_LOAD||!p[j].p_memsz)continue;
 if(!look<char>(p[j].p_offset,p[j].p_filesz)||p[j].p_vaddr<At||p[j].p_vaddr+p[j].p_memsz>0x7f000000ull)return bad("the C code is too large");
 segments.push_back(p[j]);}
 for(int j=0;j<e->e_shnum;j++){
 if((s[j].sh_type==SHT_RELA||s[j].sh_type==SHT_REL)&&s[j].sh_size)return bad("a relocation is left for the start of the program");
 if((s[j].sh_type==SHT_INIT_ARRAY||s[j].sh_type==SHT_FINI_ARRAY||s[j].sh_type==SHT_PREINIT_ARRAY)&&s[j].sh_size)return bad("constructors and destructors in C are not supported");}
 for(int j=0;j<e->e_shnum;j++){
 if(s[j].sh_type!=SHT_SYMTAB)continue;
 auto*v=look<Elf64_Sym>(s[j].sh_offset,s[j].sh_size/sizeof(Elf64_Sym));if(!v||s[j].sh_link>=e->e_shnum)return bad("ld gave a broken image");
 const Elf64_Shdr&names=s[s[j].sh_link];const char*text=look<char>(names.sh_offset,names.sh_size);if(!text||!names.sh_size||text[names.sh_size-1])return bad("ld gave a broken image");
 for(size_t q=0;q<s[j].sh_size/sizeof(Elf64_Sym);q++){
 if(v[q].st_name>=names.sh_size)return bad("ld gave a broken image");
 std::string name=text+v[q].st_name;int type=ELF64_ST_TYPE(v[q].st_info),bind=ELF64_ST_BIND(v[q].st_info);
 if(type==STT_TLS)return bad("thread-local data is not supported: "+name);
 if(type==STT_GNU_IFUNC)return bad("a function chosen at the start of the program is not supported: "+name);
 if(bind==STB_LOCAL||name.empty())continue;
 if(v[q].st_shndx==SHN_UNDEF)return bad("undefined reference to `"+name+"'"); // a weak one, which ld lets pass as 0
 if(type==STT_FUNC&&v[q].st_shndx<SHN_LORESERVE)symbols.push_back({name,v[q].st_value});}}
 if(local)return bad("thread-local data is not supported");
 return true;}
 // The program with the C code behind it. The kernel takes the program headers from wherever e_phoff says.
 std::string attach(const char*image,size_t size)const{
 std::string out(image,size);
 const Elf64_Ehdr e=*reinterpret_cast<const Elf64_Ehdr*>(image);
 std::vector<Elf64_Phdr>all(e.e_phnum);memcpy(all.data(),image+e.e_phoff,e.e_phnum*sizeof(Elf64_Phdr));
 for(auto p:segments){
 out.resize((out.size()+4095)/4096*4096+p.p_vaddr%4096);
 const U from=p.p_offset;p.p_offset=out.size();p.p_paddr=p.p_vaddr;p.p_align=4096;out.append(elf,from,p.p_filesz);all.push_back(p);}
 out.resize((out.size()+7)&~size_t(7));
 auto*to=reinterpret_cast<Elf64_Ehdr*>(out.data());to->e_phoff=out.size();to->e_phnum=all.size();
 out.append(reinterpret_cast<const char*>(all.data()),all.size()*sizeof(Elf64_Phdr));return out;}
};
// Puts the names on the card for linkedC(), or takes those of the request before away.
inline void publishC(const CLink*c){
 static Buffer slots,names;static bool there=false;
 CLinked v{};
 if(!c||c->symbols.empty()){if(!there)return;}
 else{
 unsigned size=4;while(size<2*c->symbols.size()+1)size*=2;
 std::vector<CName>slot(size,CName{});std::string text;
 for(auto&[name,address]:c->symbols){
 U h=hashC(name.data(),name.size());unsigned p=h;while(slot[p&(size-1)].address)p++;
 slot[p&(size-1)]={int(name.size()),int(text.size()),h,address};text+=name;}
 auto*a=slots.get<CName>(size);auto*b=names.get<char>(text.size());
 GPU(cudaMemcpy(a,slot.data(),size*sizeof(CName),cudaMemcpyHostToDevice));GPU(cudaMemcpy(b,text.data(),text.size(),cudaMemcpyHostToDevice));
 v={a,b,size-1};}
 GPU(cudaMemcpyToSymbol(cLinked,&v,sizeof v));there=v.slot;}
