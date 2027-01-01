#pragma once
// The lexer numbers the words the parser asks about, so a keyword test is one load of the
// token. An identifier token keeps -1-number in `mate`, and -1 when it is no keyword.
// A word listed here is not reserved: the parser decides where it is a name.
#define KEYWORDS X(_)X(assert)X(bool)X(break)X(catch)X(continue)X(defer)X(derive)X(else)X(enum)X(errdefer)\
 X(fail)X(fails)X(false)X(fn)X(for)X(from)X(if)X(in)X(is)X(layer)X(let)X(linear)X(loop)X(match)X(move)X(mut)\
 X(namespace)X(const)X(type)X(where)X(requires)X(ensures)X(trait)X(impl)X(buf)X(Self)X(intrinsic)X(needs)X(priv)X(prop)X(provide)X(pub)X(quote)X(return)X(service)X(std)X(struct)X(test)X(true)X(try)X(view)X(while)X(recur)X(region)X(self)X(bundle)X(scope)X(fork)
namespace keyword {
constexpr int Longest=9;
// Up to eight bytes of a word, little-endian, with the ninth folded into the length byte's place
// by the caller: only "namespace" is that long.
__host__ D constexpr U pack(const char*w,int len){U v=0;for(int j=0;j<len&&j<8;j++)v|=(U)(unsigned char)w[j]<<(8*j);return v;}
__host__ D constexpr int size(const char*w){int n=0;while(w[n])n++;return n;}
enum Number{None,
#define X(w) N_##w,
KEYWORDS
#undef X
};
// Escaped names have word number zero. Contextual words, including view,
// are names here. The wildcard is allowed only in binding positions.
D constexpr bool reserved(int word){
 switch(word){
 case N_namespace:case N_priv:case N_fn:case N_struct:case N_enum:case N_const:case N_test:
 case N_requires:case N_ensures:case N_mut:case N_move:case N_let:case N_if:case N_else:
 case N_match:case N_loop:case N_for:case N_recur:case N_continue:case N_while:case N_return:
 case N_break:case N_region:case N_self:case N_Self:case N_true:case N_false:return true;
 default:return false;}}
__host__ D constexpr int number(U v,int len,char ninth){
 if(len==9)return v==pack("namespac",8)&&ninth=='e'?N_namespace:v==pack("intrinsi",8)&&ninth=='c'?N_intrinsic:0;
 if(len>8)return 0;
 switch(v){
#define X(w) case pack(#w,8<size(#w)?8:size(#w)):return size(#w)==len?N_##w:0;
KEYWORDS
#undef X
 }
 return 0;}
__host__ D constexpr int find(const char*w){int n=size(w);return number(pack(w,n),n,n==9?w[8]:0);}
template<int N> struct Known{static_assert(N>0,"add the word to KEYWORDS");enum{value=N};};
}
#define W(w) ((int)keyword::Known<keyword::find(w)>::value)
