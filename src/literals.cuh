#pragma once
#include "common.cuh"

namespace literal {
D inline int hexDigit(unsigned char c){
 if(c>='0'&&c<='9')return c-'0';
 c|=32;
 return c>='a'&&c<='f'?c-'a'+10:-1;
}

// Returns the next byte offset or -1. The caller supplies the exclusive bound.
// Text retains the source spelling so lowering can reuse this exact decoder.
D inline int escape(const char*s,int i,int end,int&scalar){
 if(++i>=end)return -1;
 int c=s[i++];
 switch(c){
 case 'n':scalar=10;break;
 case 'r':scalar=13;break;
 case 't':scalar=9;break;
 case '0':scalar=0;break;
 case 34:case 39:case 92:scalar=c;break;
 case 'x':{
 if(end-i<2)return -1;
 int a=hexDigit(s[i]),b=hexDigit(s[i+1]);
 if(a<0||a>7||b<0)return -1;
 scalar=a*16+b;return i+2;}
 case 'u':{
 if(i>=end||s[i++]!='{')return -1;
 if(i<end&&s[i]=='+')i++;
 int start=i;scalar=0;
 for(;i<end&&s[i]!='}';i++){
 int d=hexDigit(s[i]);
 if(d<0||scalar>0x10fff)return -1;
 scalar=scalar*16+d;}
 if(i==start||i==end||(scalar>=0xd800&&scalar<=0xdfff))return -1;
 return i+1;}
 default:return -1;
 }
 return i;
}

// Check the complete sequence at each lead byte. A continuation must belong
// to a lead within three bytes, even inside a skipped line comment.
D inline int width(unsigned c){
 return c<128?1:c<194?0:c<224?2:c<240?3:c<245?4:0;
}
D inline bool valid(const unsigned char*s,int i,int n){
 unsigned c=s[i];
 if(c<192){
 for(int j=1;j<=3&&j<=i;j++)if(s[i-j]>=192||s[i-j]<128)return width(s[i-j])>j;
 return false;}
 int w=width(c);
 if(!w||n-i<w)return false;
 for(int k=1;k<w;k++)if((s[i+k]&192)!=128)return false;
 return !(c==224&&s[i+1]<160)&&!(c==237&&s[i+1]>=160)
     &&!(c==240&&s[i+1]<144)&&!(c==244&&s[i+1]>=144);
}

D inline int character(const char*s,int i,int n,int&scalar){
 if(++i>=n||s[i]==39||s[i]==10||s[i]==13)return -1;
 if(s[i]==92)i=escape(s,i,n,scalar);
 else{
 unsigned c=(unsigned char)s[i++];
 int w=width(c);
 if(!w||n-i<w-1)return -1;
 scalar=w==1?c:c&(127>>w);
 for(int k=1;k<w;k++)scalar=scalar*64+(s[i++]&63);}
 return i>=0&&i<n&&s[i]==39?i+1:-1;
}
}
