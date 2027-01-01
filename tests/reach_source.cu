// Requires references.cuh, reach.cuh and the sparse publication kernels.
// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/reach_source.cu build/front.o -o build/reach_source
// bench/gpu.sh check build/reach_source
#define main compilerDriverMain
#include "compiler.cu"
#undef main
#include "references.cuh"
#include "reach.cuh"
#include <cassert>
#include <fstream>
#include <sys/wait.h>

template<class T> T* managedArray(int n){
 T*p;GPU(cudaMallocManaged(&p,n*sizeof(T)));memset(p,0,n*sizeof(T));return p;
}
static string vecSource(){
 std::ifstream f("ref/blood/std/vec.blood");assert(f);
 string text((std::istreambuf_iterator<char>(f)),{}),src="namespace std;\n";
 for(string prefix:{"pub struct std.Vec<","pub fn std.buf.push<","pub fn std.buf.len<",
                    "pub fn std.Vec.push<","pub fn std.Vec.len<"}){
   auto start=text.find(prefix);assert(start!=string::npos);
   auto end=text.find('\n',start);assert(end!=string::npos);
   if(text[end-1]=='{'){end=text.find("\n}\n",end);assert(end!=string::npos);end+=2;}
   src+=text.substr(start,end-start)+"\n";
 }
 return src;
}
static void executeImage(const std::vector<unsigned char>&image){
 char exe[]="build/reached-XXXXXX";int fd=mkstemp(exe);assert(fd>=0);
 assert(write(fd,image.data(),image.size())==ssize_t(image.size()));assert(!fchmod(fd,0700));assert(!close(fd));
 int pid=fork();assert(pid>=0);
 if(!pid){execl(exe,exe,nullptr);_exit(127);}
 int rc;assert(waitpid(pid,&rc,0)==pid);unlink(exe);
 assert(WIFEXITED(rc)&&WEXITSTATUS(rc)==42);
}
int main(){
 GPU(cudaDeviceSetLimit(cudaLimitStackSize,StackBytes));
 // Keep the prelude and upstream declarations across independent application requests.
 string lib=vecSource();
 // One item has no body, so its head fails before it has an end token.
 // Another calls the missing Eq operation on a library implementation.
 lib.insert(lib.find('\n')+1,
   "pub struct std.NoBody\n"
   "pub struct std.Key { x: u64 }\n"
   "impl Eq for std.Key {}\n"
   "pub fn std.missing() -> u8 { let a = std.Key { x: 2 }\n if a == a { 42 } else { 1 } }\n");
 lib+="pub fn std.unused() -> u64 { 13 }\n"
   "pub struct std.Broken { item: Missing }\n"
   "pub struct std.Wrapper { inner: std.Broken }\n";
 string app=R"(pub fn main() -> u8 {
    let v: std.Vec<u64> = [10, 20]
    v.push(39)
    (v.len() + v[2]).to_u8()
}
)";
 char file[]="build/reach-lib-XXXXXX";int fd=mkstemp(file);assert(fd>=0);
 assert(write(fd,lib.data(),lib.size())==ssize_t(lib.size()));assert(!close(fd));
 keep({file});unlink(file);
 const int base=kept.items,vec=PreludeItems+4;
 assert(library.items==base&&base==vec+8);
 Job g;Report report;
 auto sync=[&](){GPU(cudaMemcpy(&report,g.r,sizeof report,cudaMemcpyDeviceToHost));};
 auto check=[&](){
   sync();
   if(report.error){fprintf(stderr,"error %d at %d\n",report.error,report.pos);exit(2);}
 };
 int count;
 auto request=[&](const string&input){
   starts={0};
   memcpy(source.reserve(input.size()+8),input.data(),input.size());
   assert(analyse(input.size(),g,count,scratch,report,false,false,0,MinTypeSlots));check();
   assert(g.base==base);
 };
 auto download=[&](){
   std::vector<unsigned char> out(report.bytes);
   GPU(cudaMemcpy(out.data(),g.out,out.size(),cudaMemcpyDeviceToHost));
   return out;
 };
 request(app);
 int nf=report.nf,nt=report.nt;
 Decl head{};
 GPU(cudaMemcpy(&head,g.d+PreludeItems,sizeof head,cudaMemcpyDeviceToHost));
 assert(head.failure&&!head.end);
 // The dense reference image contains just the good code after the failed items.
 Job all=g;all.base=vec;
 generate<<<nf,64>>>(all);layout<<<1,256>>>(all);publish<<<nf,64>>>(all);check();
 int direct=report.bytes;executeImage(download());

 auto*spans=managedArray<int2>(nf);auto*refs=managedArray<int>(nt);
 auto*positions=managedArray<int>(nt);auto*used=managedArray<int>(1);
 ReachChecks checks{spans,refs,library.errors,positions,library.blocked};
 ReachList list{managedArray<int>(nf),managedArray<int>(1),managedArray<unsigned>((nf+31)/32)};
 auto reach=[&](){
   GPU(cudaMemset(used,0,sizeof(int)));
   refer<<<nf-base,1>>>(g,base,spans,refs,positions,used,nt);
   GPU(cudaMemset(list.count,0,4));GPU(cudaMemset(list.seen,0,4*((nf+31)/32)));
   seedReferences<<<nf-base,64>>>(g,base,list,checks);
   followReferences<<<1,256>>>(g,base,library.graph,list,checks);
 };
 std::vector<unsigned char> image;
 for(int run=0;run<3;run++){
   if(run)request(app);
   reach();check();
   assert(*list.count==3&&list.ids[0]==vec+3&&list.ids[1]==vec+4&&list.ids[2]==base);
   GPU(cudaMemset(g.out,0,g.room));
   int blocks=run==0?1:run==1?2:1024;
   GPU(cudaMemset(&g.r->bytes,0,sizeof(int)));
   generateReached<<<blocks,64>>>(g,list.ids,list.count);
   layoutReached<<<1,256>>>(g,list.ids,list.count);
   publishReached<<<blocks,64>>>(g,list.ids,list.count);check();
   assert(report.bytes<direct);
   if(!run){image=download();executeImage(image);}
   else assert(download()==image);
 }
 // Wrapper has no code, but its field type failed to compile. The library
 // must report that error only on use and recover on the next request.
 string bad="fn unused(w: std.Wrapper) {}\npub fn main() -> u8 { 42 }\n";
 request(bad);
 publishUsed(g,count,report.nt-kept.tokens+1);sync();
 int expected=kept.bytes+bad.find("std.Wrapper");
 U blocked=0;
 GPU(cudaMemcpy(&blocked,library.blocked+vec+7,sizeof blocked,cudaMemcpyDeviceToHost));
 if(!blocked||report.error!=int(blocked)||report.pos!=expected){
   fprintf(stderr,"expected diagnostic %d at %d, got %d at %d\n",int(blocked),expected,report.error,report.pos);
   return 1;
 }
 string missing="pub fn main() -> u8 { std.missing() }\n";
 request(missing);
 publishUsed(g,count,report.nt-kept.tokens+1);sync();
 if(report.error!=4||report.pos<kept.bytes){
   fprintf(stderr,"missing impl operation: expected type mismatch in user code, got %d at %d\n",report.error,report.pos);
   return 1;
 }
 request(app);
 publishUsed(g,count,report.nt-kept.tokens+1);check();
 assert(download()==image);
 printf("Vec source: direct %d B, sparse %zu B, exit 42, four identical builds, diagnostic at %d\n",
        direct,image.size(),expected);
}
