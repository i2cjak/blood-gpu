#pragma once
// Correctly rounded decimal to binary floating point, for literals.
struct Wide{
 static constexpr int N=42; // 10^343 times a 64-bit mantissa, shifted by 65
 unsigned v[N];
 D void set(U x){for(int j=0;j<N;j++)v[j]=0;v[0]=x;v[1]=x>>32;}
 D void times(unsigned m,int words=N){U c=0;for(int j=0;j<words;j++){c+=(U)v[j]*m;v[j]=c;c>>=32;}}
 D int bits()const{for(int j=N-1;j>=0;j--)if(v[j])return 32*j+32-__clz(v[j]);return 0;}
 D void left(int n){
 int w=n/32,b=n%32;
 for(int j=N-1;j>=0;j--){unsigned hi=j>=w?v[j-w]:0,lo=j>w?v[j-w-1]:0;v[j]=b?hi<<b|lo>>(32-b):hi;}}
 D void half(){for(int j=0;j<N;j++)v[j]=v[j]>>1|(j+1<N?v[j+1]<<31:0);}
 D bool less(const Wide&o,int words=N)const{for(int j=words-1;j>=0;j--)if(v[j]!=o.v[j])return v[j]<o.v[j];return false;}
 D void minus(const Wide&o,int words=N){U c=0;for(int j=0;j<words;j++){U x=(U)v[j]-o.v[j]-c;v[j]=x;c=x>>63;}}
};
// mantissa * 10^exponent as the bits of an f64, or of an f32 when single is set.
D __noinline__ U wideBits(U mantissa,int exponent,bool single){
 if(!mantissa||exponent<-343)return 0;
 int p=single?24:53,low=single?-126:-1022;
 U infinity=single?0x7f800000ull:0x7ffull<<52;
 if(exponent>308)return infinity;
 Wide n,m;n.set(mantissa);m.set(1);
 for(int j=0;j<exponent;j++)n.times(10);
 for(int j=0;j<-exponent;j++)m.times(10);
 // Scale so that the quotient has 64 or 65 bits.
 int s=64-(n.bits()-m.bits());
 if(s>0)n.left(s);else m.left(-s);
 m.left(65);unsigned __int128 q=0;
 for(int j=0;j<66;j++){q<<=1;if(!n.less(m)){n.minus(m);q|=1;}m.half();}
 int size=(q>>64)?65:(q>>63)?64:63,e=size-1-s;
 int keep=e<low?p-(low-e):p;if(keep<0)return 0;
 int drop=size-keep;
 U r=(U)(q>>drop);unsigned __int128 rest=q&(((unsigned __int128)1<<drop)-1),mid=(unsigned __int128)1<<(drop-1);
 if(rest>mid||(rest==mid&&(n.bits()||(r&1))))r++;
 // A carry out of the mantissa moves into the exponent field on its own.
 if(e>=low)r+=(U)(e-low)<<(p-1);
 return r>infinity?infinity:r;}
// The same for any literal. When the mantissa and the power of ten are both exact in the type,
// one multiplication or division rounds correctly, and most literals are that short.
D U decimalBits(U mantissa,int exponent,bool single){
 int n=exponent<0?-exponent:exponent;
 if(mantissa>>(single?24:53)||n>(single?10:22))return wideBits(mantissa,exponent,single);
 if(single){
 float v=mantissa,ten=1;while(n--)ten*=10;
 v=exponent<0?v/ten:v*ten;unsigned bits;memcpy(&bits,&v,4);return bits;}
 double v=mantissa,ten=1;while(n--)ten*=10;
 v=exponent<0?v/ten:v*ten;U bits;memcpy(&bits,&v,8);return bits;}
D U doubleToF16(U bits){
 unsigned sign=(unsigned)((bits>>48)&0x8000u);
 U a=bits&0x7fffffffffffffffull;
 if(a>=0x7ff0000000000000ull)return sign|(a>0x7ff0000000000000ull?(0x7e00u|(unsigned)((a>>42)&0x3ffu)):0x7c00u);
 if(a>=0x40f0000000000000ull)return sign|0x7c00u;
 if(a>=0x3f10000000000000ull)return sign|(unsigned)(((a-0x3f00000000000000ull)+0x1ffffffffffull+((a>>42)&1ull))>>42);
 if(a<0x3e60000000000000ull)return sign;
 int s=1051-(int)(a>>52);
 U m=(a&0xfffffffffffffull)|0x10000000000000ull;
 U lsb=(m>>s)&1ull;
 return sign|(unsigned)((m+lsb+((1ull<<(s-1))-1ull))>>s);}

// After overflow the leading 19 or 20 significant digits still give a
// lower bound less than 0.01 ulp below the input. Its nearest float can only
// be correct or one too low. Compare the original digits to the midpoint
// above it, including the tie between zero and the smallest subnormal.
D __noinline__ U roundTail(U bits,int power,const char*text,int len,bool single){
 if(bits>=(single?0x7f800000ull:0x7ff0000000000000ull)||power < (single?-46:-324))return bits;
 int p=single?23:52,exp=int(bits>>p);
 U sig=(bits&((1ull<<p)-1))|(exp?1ull<<p:0);
 // midpoint = (2*sig+1) * 2^(max(exp,1)-bias-p-1). Scale by the
 // leading decimal digit's place; neither operand needs over 1100 bits.
 int shift=(exp?exp:1)-(single?151:1076);
 // The largest denominator is 2^150 or 2^1075. Leave room for ten times the remainder.
 int words=single?5:34;
 Wide n,m;n.set(2*sig+1);m.set(1);
 if(shift>0)n.left(shift);else m.left(-shift);
 for(int i=0;i<power;i++)m.times(10,words);
 for(int i=0;i>power;i--)n.times(10,words);
 bool leading=true;
 for(int i=0;i<len;i++){
 int c=text[i];
 if(c=='.'||c=='_')continue;
 if(c<'0'||c>'9')break;
 if(leading&&c=='0')continue;
 leading=false;
 int digit=c-'0';
 while(digit--){if(n.less(m,words))return bits+1;n.minus(m,words);}
 if(!n.less(m,words))return bits;
 n.times(10,words);}
 return bits+(!n.bits()&&(bits&1));}
