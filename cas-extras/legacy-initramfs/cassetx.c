/* cassetx — freestanding aarch64 SELinux/xattr helper (no libc, static).
 *   cassetx <path> <context>        set security.selinux
 *   cassetx -g <path>               get security.selinux  (prints value)
 *   cassetx -m <path> <octal>       chmod
 *   cassetx -o <path> <uid> <gid>   chown
 * exit 0 = OK, 1 = FAIL (prints rc)
 */
typedef unsigned long u64;
static long sys3(long n,long a,long b,long c){
  register long x8 asm("x8")=n; register long x0 asm("x0")=a; register long x1 asm("x1")=b; register long x2 asm("x2")=c;
  asm volatile("svc #0":"+r"(x0):"r"(x8),"r"(x1),"r"(x2):"memory"); return x0;
}
static long sys4(long n,long a,long b,long c,long d){
  register long x8 asm("x8")=n; register long x0 asm("x0")=a; register long x1 asm("x1")=b; register long x2 asm("x2")=c;
  register long x3 asm("x3")=d;
  asm volatile("svc #0":"+r"(x0):"r"(x8),"r"(x1),"r"(x2),"r"(x3):"memory"); return x0;
}
static long sys5(long n,long a,long b,long c,long d,long e){
  register long x8 asm("x8")=n; register long x0 asm("x0")=a; register long x1 asm("x1")=b; register long x2 asm("x2")=c;
  register long x3 asm("x3")=d; register long x4 asm("x4")=e;
  asm volatile("svc #0":"+r"(x0):"r"(x8),"r"(x1),"r"(x2),"r"(x3),"r"(x4):"memory"); return x0;
}
static long slen(const char*s){ long n=0; while(s[n])n++; return n; }
static void put(const char*s){ sys3(64,1,(long)s,slen(s)); }
static void putn(long v){ char b[24]; int i=23; b[i]=0; if(v==0){put("0");return;} int neg=v<0; if(neg)v=-v;
  while(v>0){b[--i]='0'+(v%10); v/=10;} if(neg)b[--i]='-'; put(b+i); }
static int streq(const char*a,const char*b){ while(*a&&*b){ if(*a!=*b) return 0; a++;b++;} return *a==*b; }
static long parsenum(const char*s){ long v=0; int base=10; if(s[0]=='0'&&(s[1]=='x'||s[1]=='X')){base=16;s+=2;}
  for(;;s++){ int d; if(*s>='0'&&*s<='9')d=*s-'0'; else if(base==16&&*s>='a'&&*s<='f')d=*s-'a'+10;
  else if(base==16&&*s>='A'&&*s<='F')d=*s-'A'+10; else break; v=v*base+d; } return v; }
static void die(long rc){ put("cassetx: FAIL rc="); putn(rc); put("\n"); sys3(94,1,0,0); }
void _start(void){
  u64 *sp; asm volatile("mov %0, sp":"=r"(sp));
  long argc=(long)sp[0]; char**argv=(char**)(sp+1);
  long rc;
  if(argc<3){ put("usage: cassetx <path> <ctx> | -g <path> | -m <path> <octal> | -o <path> <uid> <gid>\n"); sys3(94,2,0,0); }
  if(streq(argv[1],"-g")){
    char buf[256]; long n=sys4(8,(long)argv[2],(long)"security.selinux",(long)buf,255);
    if(n<0) die(n);
    buf[n]=0; put(buf); put("\n"); sys3(94,0,0,0);
  } else if(streq(argv[1],"-m")){
    rc=sys4(53,(long)-100,(long)argv[2],parsenum(argv[3]),0);   /* fchmodat */
    if(rc<0) die(rc);
  } else if(streq(argv[1],"-o")){
    if(argc<5){ put("cassetx: -o needs uid gid\n"); sys3(94,2,0,0); }
    rc=sys5(54,(long)-100,(long)argv[2],parsenum(argv[3]),parsenum(argv[4]),0); /* fchownat */
    if(rc<0) die(rc);
  } else {
    rc=sys5(5,(long)argv[1],(long)"security.selinux",slen(argv[2])+1,(long)argv[2],0); /* setxattr */
    if(rc<0) die(rc);
  }
  put("cassetx: OK\n"); sys3(94,0,0,0);
}
