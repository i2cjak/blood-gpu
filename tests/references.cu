// What declarations name, resolved by the real front end. Items before `fn boundary` play std.
// nvcc -std=c++17 -arch=sm_120 -O2 -Isrc tests/references.cu build/front.o -o build/references
#include "common.cuh"
#include "tree.cuh"
#include "arena.cuh"
#include "references.cuh"
#include <cassert>
#include <cstring>
#include <map>
#include <set>
#include <string>
#include <vector>
using std::string;
void frontend(Source g,bool special);
static const char text[]=R"(namespace std;
pub struct std.Vec<T> { items: buf<T> }
pub struct std.Map { rows: std.Vec<u64>, kind: Kind }
pub enum Kind { Vec, Pair(Map, Mode), Mode }
pub enum Mode { On, Off }
pub trait std.Show { fn show(a: Self) -> u64 }
pub const LIMIT: u64 = 9
pub const std.rt.CAP: u64 = LIMIT
pub fn std.Vec.len<T>(v: std.Vec<T>) -> u64 { v.items.len() }
pub service std.sys.Net { fn dial(a: u64) -> u64 }
pub layer std.sys.Net.Fake: std.sys.Net { fn dial(a: u64) -> u64 { a + LIMIT } }
impl std.Show for Mode { fn show(a: Mode) -> u64 { std.rt.CAP } }
priv struct Hidden { x: u64 }
fn boundary() -> u64 { 0 }
namespace app;
enum Local { Mode, Map, Has(std.Mode) }
fn plain(vec: u64, mode: u64) -> u64 { let len = vec
  len + mode }
fn generic<Mode>(x: Mode) -> Mode { x }
fn uses(m: std.Map) -> u64 { let k = std.Kind.Vec
  if m.rows.len() > std.rt.CAP { std.LIMIT } else { std.Vec.len(m.rows) } }
fn twice(a: std.Mode, b: std.Mode) -> std.Mode { a }
fn hidden() -> u64 { Hidden + 1 }
fn fake() -> u64 needs { std.sys.Net } { provide std.sys.Net.Fake { 1 } }
struct Mine { v: std.Vec<std.Mode> }
pub fn main() -> u8 { 0 }
)";
template<class T> std::vector<T> host(const T*p,int n){
 std::vector<T>v(n);GPU(cudaMemcpy(v.data(),p,n*sizeof(T),cudaMemcpyDeviceToHost));return v;}
template<class T> T*zeroed(int n){T*p;GPU(cudaMalloc(&p,n*sizeof(T)));GPU(cudaMemset(p,0,n*sizeof(T)));return p;}
int main(){
 GPU(cudaDeviceSetLimit(cudaLimitStackSize,20480));
 string s=text;std::vector<int>starts{0,int(s.size())};
 s+="enum Ordering{Less,Equal,Greater}trait Eq{fn eq(a:Self,b:Self)->bool}trait Ord{fn cmp(a:Self,b:Self)->Ordering}struct Range{cur:u64,end:u64}enum Option<T>{None,Some(T)}enum Result<T,E>{Ok(T),Err(E)}\n";
 int n=s.size(),cap=n/8+1,files=(n+4)&~3;s.resize(files+starts.size()*4);memcpy(&s[files],starts.data(),starts.size()*4);
 Report r{};r.entry=-1;
 Source src{zeroed<char>(s.size()+8),zeroed<Token>(n+Before+After)+Before,zeroed<RequestReport>(1),zeroed<int>(cap),nullptr,n,cap,int(starts.size())};
 src.files=(int*)(src.s+files);
 GPU(cudaMemcpy(src.r,&r,sizeof r,cudaMemcpyHostToDevice));GPU(cudaMemcpy(src.s,s.data(),s.size(),cudaMemcpyHostToDevice));
 frontend(src,false);r=host(src.r,1)[0];assert(!r.error&&r.nf>0);
 int nf=r.nf,nt=r.nt;src.cap=nf;
 Job g{src,zeroed<Decl>(nf),zeroed<Function>(nf),zeroed<unsigned char>(1<<20),1<<20,{zeroed<int>(tableSize(nf)),tableSize(nf)-1},reserveTypes(n,nf,src.r)};
 int*pool=zeroed<int>(4*(nt+After));items<<<nf,1>>>(g,pool);allot(g,nt,r);
 auto d=host(g.d,nf);auto t=host(g.t,nt);
 auto spell=[&](int x){return s.substr(t[x].pos,t[x].len);};
 auto name=[&](int i){string z=spell(d[i].name);return d[i].member?z+"."+spell(d[i].member):z;};
 int base=0;while(base<nf&&name(base)!="boundary")base++;assert(base<nf);
 int2*spans=zeroed<int2>(nf);int*refs=zeroed<int>(nt),*at=zeroed<int>(nt),*used=zeroed<int>(1);
 refer<<<nf,1>>>(g,base,spans,refs,at,used,nt);
 r=host(g.r,1)[0];if(r.error)fprintf(stderr,"error %d at %d\n",r.error,r.pos);assert(!r.error);
 int total=host(used,1)[0];auto sp=host(spans,nf);auto rf=host(refs,total);auto ps=host(at,total);
 std::map<string,std::multiset<string>>got;
 for(int i=0;i<nf;i++){
 string who=d[i].tag==Impl?"impl":name(i);
 if(d[i].owner>=0)who=(d[d[i].owner].tag==Impl?string("impl"):name(d[i].owner))+":"+who;
 for(int j=sp[i].x;j<sp[i].x+sp[i].y;j++){
 assert(rf[j]>=0&&rf[j]<base);
 // The position is the start of the path, inside the item that names it.
 assert(ps[j]>=t[d[i].begin].pos&&ps[j]<=t[d[i].end-1].pos&&(isalpha(s[ps[j]])));
 got[who].insert(name(rf[j]));}}
 const std::map<string,std::multiset<string>>want{
 {"Map",{"Vec","Kind"}},{"Kind",{"Map","Mode"}},{"CAP",{"LIMIT"}},{"Vec.len",{"Vec"}},
 {"Net.Fake",{"Net","LIMIT"}},{"Net.Fake:dial",{"LIMIT"}},
 {"impl",{"Show","Mode","Mode","CAP"}},{"impl:show",{"Mode","CAP"}},
 {"Local",{"Mode"}},{"uses",{"Map","Kind","CAP","LIMIT","Vec"}},{"twice",{"Mode","Mode","Mode"}},
 {"fake",{"Net","Net","Net.Fake"}},{"Mine",{"Vec","Mode"}}};
 int bad=0;
 auto show=[&](const char*w,const std::multiset<string>&v){fprintf(stderr,"  %s:",w);for(auto&x:v)fprintf(stderr," %s",x.c_str());fputs("\n",stderr);};
 std::set<string>keys;for(auto&x:got)keys.insert(x.first);for(auto&x:want)keys.insert(x.first);
 for(auto&k:keys){auto a=got.count(k)?got[k]:std::multiset<string>{},b=want.count(k)?want.at(k):std::multiset<string>{};
 if(a!=b){bad++;fprintf(stderr,"%s\n",k.c_str());show("got",a);show("want",b);}}
 // Without std nothing is recorded.
 GPU(cudaMemset(used,0,4));refer<<<nf,1>>>(g,0,spans,refs,at,used,nt);
 if(host(used,1)[0]||host(g.r,1)[0].error){bad++;fprintf(stderr,"references without std\n");}
 // Too little room is an error, not a write past the end.
 GPU(cudaMemset(used,0,4));refer<<<nf,1>>>(g,base,spans,refs,at,used,1);
 r=host(g.r,1)[0];if(r.error!=8){bad++;fprintf(stderr,"overflow gave error %d\n",r.error);}
 if(bad)return 1;
 printf("%d references of %d items match, and overflow is reported\n",total,nf);}
