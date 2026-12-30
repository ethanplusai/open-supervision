// Open Supervision · studio-lit glass with an inset porcelain aperture.
// Procedural app artwork. Build time only, no rendering loop in the app.
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <dispatch/dispatch.h>
#include <algorithm>
#include <cmath>
#include <vector>
#include <cstdlib>
#include <cstring>
using namespace std;

struct C {
    double r,g,b,a=1;
    C operator+(C v)const{return {r+v.r,g+v.g,b+v.b,1};}
    C operator*(double f)const{return {r*f,g*f,b*f,1};}
};
double sat(double x){return clamp(x,0.,1.);}
double s(double a,double b,double x){double t=sat((x-a)/(b-a));return t*t*(3-2*t);}
double b(double x){return exp(-x*x);}
double spot(double x,double y){return b(x)*b(y);}
C mix(C a,C c,double f){f=sat(f);return a*(1-f)+c*f;}
const C white{1,1,1},ice{.68,.99,1},aqua{.08,.99,.88},blue{.06,.43,1},ink{.005,.044,.17};
double squircle(double x,double y){
    x=max(0.,abs(x)-.39); y=max(0.,abs(y)-.39);
    return pow(pow(x,2.6)+pow(y,2.6),1/2.6)-.54;
}
double edge(double x,double y,bool tile){
    if(tile)return squircle(x,y);
    // Superelliptic lens, with a shallow chamfer.
    return pow(pow(abs(x),2.45)+pow(abs(y),2.45),1/2.45)-1;
}
C crystal(double x,double y,double d,bool tile) {
    double t=atan2(y,x), r=d+1;
    double up=-.82*y-.5*x,right=.9*x-.28*y;
    double beam=spot((x+.44)/.67,(y+.62)/.62), haze=spot((x-.8)/.5,(y+.04)/.66);
    C c=mix({.005,.055,.29},{.006,.49,.86},.32-.47*y+.3*x);
    c=c+ice*(.34*beam)+aqua*(.24*haze)+blue*(.53*spot((x+.68)/.5,(y-.42)/.56));
    // Reflected soft boxes and a sweep of light passing through the side wall.
    double cut=y+.48-.40*x-.24*x*x;
    c=c+white*(s(.1,-.08,cut)*(.10+.23*beam)*b((x+.2)/.82));
    c=c+ice*(.15*b((cut-.03)/.12)*b((x-.34)/.49));
    c=c+blue*(.43*spot((x-.03)/.7,(y-.64)/.49));
    c=c+aqua*(.38*spot((x-.32)/.74,(y-.84+.43*x*x+.15*x)/.14));
    c=c+ice*(.49*spot((x-.55)/.36,(y-.83+.54*x*x+.1*x)/.056));
    double thick=tile?.90:1;
    double i=-d/thick;
    double face=s(.15,.022,i),belt=s(.12,.072,i)*s(-.004,.029,i);
    c=mix(c,ink,.29*face+.58*belt*(.55-.48*sin(3*t)));
    c=c+ice*(.22*b((i-.093)/.04)*(.7+.3*cos(5*t)))+blue*(.34*b((i-.061)/.023));
    c=c+aqua*(.86*b((i-.042)/.025)*(.55+.45*cos(4*t+.5)));
    c=c+white*(b((i-.015)/.01)*(.53+.46*cos(4*t-.43))+.23*b((i-.006)/.003));
    c=c+ice*(b((i-.007)/.006)*(.57+.34*sin(6*t)))+ice*(.52*b((i-.077)/.005)*s(.34,.92,right));
    c=c+white*(.71*b((i-.044)/.032)*s(.57,1,up)) + white*(.49*b((i-.14)/.025)*b((t+2.03)/.43));
    c=c+ice*(.55*b((i-.20)/.062)*b((t-.44)/.25));
    c=c+white*(.50*spot((x+.81)/.05,(y+.42)/.21)+.52*spot((x-.91)/.032,(y+.16)/.26));
    if(tile)c=c+ice*(.27*spot((x+.78)/.08,y/.58));
    return c;
}
// Softly rounded almond formed by the intersection of two circular arcs.
double aperture(double x,double y){
    return hypot(x,max(0.,abs(y))+.343)-.813;
}
C iris(double x,double y,double r) {
    C c=mix({.003,.018,.098},{.01,.49,.91},.39+.48*y-.24*x);
    double angle=atan2(y,x);
    c=c+ice*(.41*spot((x+.36)/.61,(y+.61)/.51));
    c=c+aqua*(.53*b((r-.79)/.23)*s(.08,.95,y));
    c=mix(c,{.01,.15,.35},.67*s(.82,.96,r));
    c=c+ice*(.88*b((r-.985)/.021))+white*(.43*b((r-.91)/.027)*s(.1,.9,-x));
    c=c+white*(.17*b((r-.73)/.012)*s(-.25,.65,-y));
    c=c+ice*((.11+.07*cos(angle*72))*b((r-.646)/.066));
    c=mix(c,{.001,.024,.12},.87*s(.55,.48,r));
    c=c+blue*(.14*spot((x-.28)/.4,(y-.17)/.6));
    c=c+white*(.24*s(.05,-.06,y+.27-.21*x-.41*x*x)*s(.93,.57,r));
    c=c+ice*(.55*spot((x-.17)/.51,(y-.78+.91*x*x)/.08));
    c=c+white*(.93*s(.205,.148,hypot(x+.31,y+.35))+.16*spot((x+.3)/.32,(y+.34)/.32));
    c=c+white*(.93*s(.088,.060,hypot(x-.024,y+.54)));
    return c;
}
C art(double X,double Y,bool tile,int pixels){
    double x=X*(tile?1.158:1.085),y=Y*(tile?1.158:1.235);
    if(!tile){x+=.053*y; y+=.105*x+.066; x*=1-.065*y;}
    double d=edge(x,y,tile);
    if(d>0){
        if(tile)return {0,.035,.08,.29*b((max(squircle(x,y-.039),0.))/.036)};
        double j=edge(x-.055,y-.139,false);
        if(j>0){
            double side=1;
            for(int i=1;i<6;i++)side=min(side,edge(x-.055*i/6,y-.139*i/6,false));
            if(side>0)return {0,0,0,0};
        }
        double t=atan2(y,x);
        C c=mix(ink,{0,.51,.87},(.63+.36*cos(t*12))*s(-.16,0,j));
        c=c+aqua*(.65*b((j+.031)/.025)*(.7+.29*cos(t*9)));
        c=c+ice*(.46*b((j+.009)/.006)+.52*b((d-.014)/.009));
        c=c+white*(.67*b((t-.63)/.057)+.38*b((t-2.35)/.048));
        return c;
    }
    C c=crystal(x,y,d,tile);
    if(!tile){x+=.016; y+=.042;}
    double m=tile?1.021:1.016;
    x*=m;y*=m;
    double a=aperture(x,y),r=hypot(x,y);
    double e=aperture(x-.035,y-.11);
    c=mix(c,ink,(.51*s(.06,-.012,e)+.25*s(.18,.025,e)));
    if(a>0 && aperture(x-.012,y-.043)<0){
        c=mix({.075,.38,.75},{.48,.92,.99},.52+.43*cos(5*x));
        c=c+white*(.18*b((a-.01)/.009));
    }
    if(a<=0){
        double i=-a;
        c=mix({.43,.86,1},{.99,1,1},.73-1.5*y-.16*x);
        c=c+white*(.09*b((i-.015)/.012)+.04*s(.13,-.21,y));
        c=mix(c,{.10,.56,.83},.48*s(.054,.002,i)*s(-.02,.25,y));
        c=c+white*(.41*b((i-.006)/.004));
        double dia=pixels<96?.267:.299;
        c=mix(c,{.16,.55,.78},.68*b((r-dia)/.022));
        if(r<dia)c=iris(x/dia,y/dia,r/dia);
    }
    return c;
}
void render(int size, bool tile,const char* path) {
    vector<unsigned char> image(size*size*4);
    unsigned char* pixels=image.data();
    int n=size>384?2:size>128?3:6;
    dispatch_apply(size,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t row){
        for(int x=0;x<size;x++){
            double out[4]={};
            for(int j=0;j<n*n;j++){
                C q=art(2*(x+((j%n)+.5)/n)/size-1,2*(row+((j/n)+.5)/n)/size-1,tile,size);
                out[0]+=sat(q.r)*q.a;out[1]+=sat(q.g)*q.a;out[2]+=sat(q.b)*q.a;out[3]+=q.a;
            }
            for(int l=0;l<4;l++)pixels[(row*size+x)*4+l]=round(out[l]*255/(n*n));
        }
    });
    auto space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto data=CGDataProviderCreateWithData(nullptr,pixels,image.size(),nullptr);
    auto cg=CGImageCreate(size,size,8,32,size*4,space,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big,data,nullptr,false,kCGRenderingIntentDefault);
    auto url=CFURLCreateFromFileSystemRepresentation(nullptr,(const UInt8*)path,strlen(path),false);
    auto sink=CGImageDestinationCreateWithURL(url,CFSTR("public.png"),1,nullptr);
    CGImageDestinationAddImage(sink,cg,nullptr);
    if(!CGImageDestinationFinalize(sink))abort();
    CFRelease(sink);CFRelease(url);CGImageRelease(cg);CGDataProviderRelease(data);CGColorSpaceRelease(space);
}
int main(int argc,char** argv){
    if(argc!=4)return 1;
    render(atoi(argv[1]),atoi(argv[2]),argv[3]);
}
