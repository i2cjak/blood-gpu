// Read back the device token stream independently of the parser and backend.
#include "../src/common.cuh"
#include <fstream>
#include <iterator>
#include <string>
int main(int argc,char**argv){
 Buffer input,tokens,report,heads;
 for(int j=1;j<argc;j++){
 std::ifstream f(argv[j],std::ios::binary);
 if(!f)return 2;
 std::string src(std::istreambuf_iterator<char>(f),{});
 src+='\n';
 int n=src.size();
 Source g{input.get<char>(n+8),tokens.get<Token>(n+Before+After)+Before,report.get<Report>(1),heads.get<int>(n),nullptr,n,n};
 Report r;
 GPU(cudaMemcpy(g.s,src.c_str(),n+1,cudaMemcpyHostToDevice));
 for(bool special:{false,true}){
 r={};GPU(cudaMemcpy(g.r,&r,sizeof r,cudaMemcpyHostToDevice));
 frontend(g,special);
 GPU(cudaMemcpy(&r,g.r,sizeof r,cudaMemcpyDeviceToHost));
 if(special||!r.special)break;}
 std::vector<Token> out(r.nt);
 GPU(cudaMemcpy(out.data(),g.t,r.nt*sizeof(Token),cudaMemcpyDeviceToHost));
 printf("%d",r.error);
 for(Token t:out)printf(" %d,%d,%d,%d",t.pos,t.len,t.k,t.mate);
 puts("");
 }
}
