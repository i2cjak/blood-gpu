#pragma once
// Open-addressed table from declaration name to declaration index.
// Load factor stays at or below one half. The lowest index owns a repeated name.
// The key is the namespace, the name and the member after its dot.
struct Names{
 int*slot;int mask;
 // The names of the items below Source::base are in the `kept` entries before slot, a power of two
 // or 0. Bit 0 tells that a library is kept or compiled, not only the built-in prelude.
 int kept=1;
 D bool library()const{return kept&1;}
 // Entry p of a table: level 0 is the request's own, and level 1 the kept one, if there is one.
 D int at(int level,unsigned p)const{int n=kept&~1;return level?(slot-n)[p&(n-1)]:slot[p&mask];}
 D int levels()const{return kept>1?2:1;}
 // A namespace is the 64-bit FNV-1a state of its dotted name, and the root is 0. Hashing can
 // resume from that state, so looking a path up below another namespace needs no text.
 D static U extend(const Source&g,U h,int name){
 h=h?(h^'.')*1099511628211ull:14695981039346656037ull;
 auto a=g.t[name];for(int j=0;j<a.len;j++)h=(h^(unsigned char)g.s[a.pos+j])*1099511628211ull;
 return h;}
 // The hash of a root or namespace item whose name is only text, inside a string.
 D static unsigned spelled(const char*z,int len,U space){
 unsigned h=2166136261u^(unsigned)(space^(space>>32));
 for(int j=0;j<len;j++)h=(h^(unsigned char)z[j])*16777619u;
 return h^(h>>15);}
 D static unsigned hash(const Source&g,int name,int member=0,U space=0){
 unsigned h=2166136261u^(unsigned)(space^(space>>32));auto a=g.t[name];
 for(int j=0;j<a.len;j++)h=(h^(unsigned char)g.s[a.pos+j])*16777619u;
 if(member){a=g.t[member];h=(h^'.')*16777619u;for(int j=0;j<a.len;j++)h=(h^(unsigned char)g.s[a.pos+j])*16777619u;}
 return h^(h>>15);}
};
inline int tableSize(int items){int n=16;while(n<2*items)n*=2;return n;}
