#pragma once
// Correctly rounded decimal to binary floating point, for literals.
struct Wide{
 static constexpr int N=42; // 10^343 times a 64-bit mantissa, shifted by 65
 unsigned v[N];
 D void set(U x){for(int j=0;j<N;j++)v[j]=0;v[0]=x;v[1]=x>>32;}
 D void times(unsigned m){U c=0;for(int j=0;j<N;j++){c+=(U)v[j]*m;v[j]=c;c>>=32;}}
 D int bits()const{for(int j=N-1;j>=0;j--)if(v[j])return 32*j+32-__clz(v[j]);return 0;}
 D void left(int n){
 int w=n/32,b=n%32;
 for(int j=N-1;j>=0;j--){unsigned hi=j>=w?v[j-w]:0,lo=j>w?v[j-w-1]:0;v[j]=b?hi<<b|lo>>(32-b):hi;}}
 D void half(){for(int j=0;j<N;j++)v[j]=v[j]>>1|(j+1<N?v[j+1]<<31:0);}
 D bool less(const Wide&o)const{for(int j=N-1;j>=0;j--)if(v[j]!=o.v[j])return v[j]<o.v[j];return false;}
 D void minus(const Wide&o){U c=0;for(int j=0;j<N;j++){U x=(U)v[j]-o.v[j]-c;v[j]=x;c=x>>63;}}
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
