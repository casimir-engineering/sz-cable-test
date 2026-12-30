// Runs as root: helper <port A> <port B> <link Gb/s> <socket>
// Pushes raw Ethernet frames from one Thunderbolt port to another port of the same Mac and counts what arrives.
// It writes no files. It reports as JSON lines on the caller's socket, and stops as soon as the caller closes it.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <pthread.h>
#include <time.h>
#include <signal.h>
#include <stdatomic.h>
#include <pthread/qos.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <ifaddrs.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/ioctl.h>
#include <sys/time.h>
#include <net/bpf.h>
#include <net/if.h>
#include <net/if_dl.h>
typedef unsigned long long U;
static const char *IF[2],*IP[2]={"192.0.2.1","198.51.100.1"}; // documentation addresses: never used by a real network
static int sock=-1; static FILE*out; static int flen,omtu; static unsigned char*frame[2];
static volatile int go,rxgo; static atomic_int ready; static double gap;
static void say(const char*f,...){va_list a;va_start(a,f);vfprintf(out,f,a);va_end(a);fputc('\n',out);fflush(out);}
static int sh(const char*f,...){char b[300];va_list a;va_start(a,f);vsnprintf(b,300,f,a);va_end(a);return system(b);}
static double now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
static void die(const char*m){say("{\"t\":\"error\",\"text\":\"%s\"}",m);exit(1);}
static int gone(){char c;ssize_t n=recv(sock,&c,1,MSG_PEEK|MSG_DONTWAIT);return n==0||(n<0&&errno!=EAGAIN&&errno!=EINTR);}
static void tick(void);
static void chk(){if(gone())exit(0);}
static void mac(const char*n,unsigned char*m){struct ifaddrs*l;getifaddrs(&l);for(struct ifaddrs*a=l;a;a=a->ifa_next)if(a->ifa_addr&&a->ifa_addr->sa_family==AF_LINK&&!strcmp(a->ifa_name,n))memcpy(m,LLADDR((struct sockaddr_dl*)a->ifa_addr),6);freeifaddrs(l);}
static int bpf(const char*n,int rx,int snap){char p[32];int fd=-1;for(int i=0;i<256;i++){snprintf(p,32,"/dev/bpf%d",i);fd=open(p,O_RDWR);if(fd>=0||errno!=EBUSY)break;}
 if(fd<0)die("macOS did not allow direct access to the port.");unsigned v=512*1024;if(rx)ioctl(fd,BIOCSBLEN,&v);struct ifreq r={0};strlcpy(r.ifr_name,n,16);if(ioctl(fd,BIOCSETIF,&r))die("The port could not be opened.");
 v=1;ioctl(fd,BIOCSHDRCMPLT,&v);if(rx){v=0;ioctl(fd,BIOCSSEESENT,&v);struct timeval tv={0,100000};ioctl(fd,BIOCSRTIMEOUT,&tv);
 struct bpf_insn in[]={BPF_STMT(BPF_LD|BPF_H|BPF_ABS,12),BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K,0x88b5,0,1),BPF_STMT(BPF_RET|BPF_K,snap),BPF_STMT(BPF_RET|BPF_K,0)};struct bpf_program pr={4,in};ioctl(fd,BIOCSETF,&pr);ioctl(fd,BIOCFLUSH);}return fd;}
struct S{int d,full;U n,by,bad;unsigned drop;};
static void*tx(void*x){struct S*s=x;pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0);int fd=bpf(IF[s->d],0,0);double nx=now();while(go){while(now()<nx){}nx+=gap;if(now()-nx>.002)nx=now();if(write(fd,frame[s->d],flen)==flen)s->n++;else usleep(20);}close(fd);return 0;}
static void*rx(void*x){struct S*s=x;int fd=bpf(IF[1-s->d],1,s->full?262144:64);unsigned bl;ioctl(fd,BIOCGBLEN,&bl);char*b=malloc(bl);pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0);ready++;while(rxgo){ssize_t r=read(fd,b,bl);if(r<=0)continue;
 for(char*p=b;p<b+r;){struct bpf_hdr*h=(void*)p;s->n++;s->by+=h->bh_datalen;if(s->full&&(h->bh_caplen!=flen||memcmp(p+h->bh_hdrlen,frame[s->d],flen)))s->bad++;p+=BPF_WORDALIGN(h->bh_hdrlen+h->bh_caplen);}}
 struct bpf_stat st={0};ioctl(fd,BIOCGSTATS,&st);s->drop=st.bs_drop;close(fd);free(b);return 0;}
struct R{double sent,recv,loss;U n,bad,by,lost;unsigned drop;};
static struct R trial(int mask,double rate,double secs,int full){chk();int ns=2,k=0;pthread_t T[8],Q[2];struct S s[8]={0},r[2]={0};go=rxgo=1;ready=0;int want=0;gap=flen*8.0*ns/(rate*1e9);
 for(int d=0;d<2;d++)if(mask>>d&1){r[d]=(struct S){d,full};pthread_create(&Q[d],0,rx,&r[d]);want++;}while(ready<want)usleep(5000);usleep(50000);double t=now();
 for(int d=0;d<2;d++)if(mask>>d&1)for(int i=0;i<ns;i++){s[k].d=d;pthread_create(&T[k],0,tx,&s[k]);k++;}
 while(now()-t<secs&&!gone()){usleep(50000);long miss=0;for(int i=0;i<k;i++)miss+=s[i].n;for(int d=0;d<2;d++)miss-=r[d].n;if(secs>4&&miss>40000)break;} // clearly losing data: no need to go on
 go=0;for(int i=0;i<k;i++)pthread_join(T[i],0);double el=now()-t;usleep(250000);rxgo=0;for(int d=0;d<2;d++)if(mask>>d&1)pthread_join(Q[d],0);chk();tick();
 struct R o={0};o.recv=1e9;for(int d=0;d<2;d++)if(mask>>d&1){U n=0;for(int i=0;i<k;i++)if(s[i].d==d)n+=s[i].n;U got=r[d].n+r[d].drop;double rv=got*(double)flen*8/el/1e9,sn=n*(double)flen*8/el/1e9,l=n>got+2?(double)(n-got)/n:n?0:1;
  if(rv<o.recv)o.recv=rv;if(sn>o.sent)o.sent=sn;if(l>o.loss)o.loss=l;if(n>got)o.lost+=n-got;o.n+=r[d].n;o.by+=r[d].by;o.bad+=r[d].bad;o.drop+=r[d].drop;}return o;}
static unsigned late; static int slow;
// 1 = clean, 0 = data lost, -1 = clean, but this Mac could not send that fast
static int level(int mask,double m,int tries,const char*ph,double*got){struct R r;int ok=0;for(int k=0;k<tries&&ok<1;k++){if(k)usleep(200000);r=trial(mask,m,1,0);late+=r.drop;ok=r.loss>1e-5?0:r.sent<m*.95?-1:1;}
 say("{\"t\":\"point\",\"phase\":\"%s\",\"at\":%.1f,\"recv\":%.2f,\"loss\":%.6f,\"late\":%u,\"ok\":%d}",ph,m,r.recv,r.loss,r.drop,ok);if(ok<0)slow++;*got=ok<0?r.recv:m;if(!ok)usleep(200000);return ok;}
// Finds the highest clean speed, then proves it: only a speed held for 5 s without losing a single frame is reported.
static double best(int mask,double top,double link,const char*ph){double lo=0,hi=top,g;for(int i=0;i<5;i++){double m=(lo+hi)/2;int k=level(mask,m,i?2:3,ph,&g);if(k==1)lo=m;else{hi=m;if(k<0&&g>lo)lo=g;}}
 // Losses near the limit come and go, so a level that failed by bad luck would cap the search: keep climbing from the best level.
 for(double m=lo+link/32;lo>0&&m<link&&level(mask,m,3,ph,&g)==1;m+=link/32)lo=m;
 double b=0,f=1;for(int i=0;lo>0&&i<8;i++,f-=i>1?.05:0){struct R r=trial(mask,lo*f,5,0);late+=r.drop;say("{\"t\":\"try\",\"phase\":\"%s\",\"at\":%.1f,\"recv\":%.2f,\"lost\":%llu}",ph,lo*f,r.recv,r.lost);if(!r.lost&&r.recv>0){b=r.recv;break;}usleep(300000);}
 say("{\"t\":\"held\",\"phase\":\"%s\",\"recv\":%.2f}",ph,b);return b;}
// Processor use of everything except this test and the kernel (which moves the test's own data).
// Sampled after every step, so programs that start or stop during the test are counted too.
struct P{int pid;U t;double sum;char nm[64];};static struct P seen[16384];static int ns0;static double t0,total,span;
static void tick(void){static int ids[16384];static double tb;if(!tb){mach_timebase_info_data_t i;mach_timebase_info(&i);tb=(double)i.numer/i.denom/1e9;}int n=proc_listpids(PROC_ALL_PIDS,0,ids,sizeof ids)/4,first=!ns0;
 for(int i=0;i<n;i++){struct rusage_info_v2 u;if(ids[i]<1||ids[i]==getpid()||proc_pid_rusage(ids[i],RUSAGE_INFO_V2,(rusage_info_t*)&u))continue;U t=u.ri_user_time+u.ri_system_time;int j=0;while(j<ns0&&seen[j].pid!=ids[i])j++;
  if(j==ns0){if(ns0==16384)continue;seen[ns0++]=(struct P){ids[i],first?t:0,0,""};}
  double c=t>=seen[j].t?(t-seen[j].t)*tb:0;double wall=now()-t0;if(!first&&c<=wall*256){seen[j].sum+=c;total+=c;if(!*seen[j].nm&&seen[j].sum>.2)proc_name(ids[i],seen[j].nm,64);} // named now: it may be gone at the end
  seen[j].t=t;}
 if(!first)span+=now()-t0;t0=now();}
static void cpu(void){int nc=1;char*nm="";size_t z=4;sysctlbyname("hw.ncpu",&nc,&z,0,0);double top=0;for(int i=0;i<ns0;i++)if(seen[i].sum>top){top=seen[i].sum;nm=seen[i].nm;}
 for(char*q=nm;*q;q++)if(*q=='"'||*q=='\\'||(unsigned char)*q<32)*q=' ';if(span>0)say("{\"t\":\"cpu\",\"cores\":%.2f,\"of\":%d,\"top\":\"%s\",\"topCores\":%.2f}",total/span,nc,nm,top/span);}
static int inactive(const char*n){return !sh("/sbin/ifconfig %s | /usr/bin/grep -q 'status: inactive'",n);}
// Cleanup lives in its own process, so the ports are put back however the test ends.
// Both ports only rejoin the bridge once the cable is unplugged: with both ends in one Mac, the bridge would loop packets forever.
static void cleaner(int fd,int*br){setsid();signal(SIGHUP,SIG_IGN);char c;while(read(fd,&c,1)>0);
 for(int i=0;i<2;i++)sh("/sbin/ifconfig %s inet %s delete; /sbin/ifconfig %s mtu %d",IF[i],IP[i],IF[i],omtu);
 if(br[0]||br[1]){for(int k=0;k<2;sleep(1))k=(inactive(IF[0])||inactive(IF[1]))?k+1:0;
  for(int i=0;i<2;i++)if(br[i])sh("/sbin/ifconfig %s down; /sbin/ifconfig bridge0 addm %s; /sbin/ifconfig %s up",IF[i],IF[i],IF[i]);}_exit(0);}
int main(int c,char**v){extern char**environ;static char*env[]={"PATH=/usr/bin:/bin:/usr/sbin:/sbin",0};environ=env;umask(077);signal(SIGPIPE,SIG_IGN);
 if(c!=5||geteuid()){fprintf(stderr,"This program is started by SZ Cable Test.\n");return 2;}IF[0]=v[1];IF[1]=v[2];
 struct sockaddr_un sa={.sun_family=AF_UNIX};struct stat st;if(strlcpy(sa.sun_path,v[4],sizeof sa.sun_path)>=sizeof sa.sun_path||lstat(v[4],&st)||!S_ISSOCK(st.st_mode))return 2;
 sock=socket(AF_UNIX,SOCK_STREAM,0);uid_t u;gid_t g;if(connect(sock,(void*)&sa,sizeof sa)||getpeereid(sock,&u,&g)||u!=st.st_uid)return 2;fcntl(sock,F_SETFD,FD_CLOEXEC);out=fdopen(sock,"w");if(!out)return 2;
 for(int i=0;i<2;i++)if(strncmp(IF[i],"en",2)||strlen(IF[i])>6||!IF[i][2]||strspn(IF[i]+2,"0123456789")!=strlen(IF[i]+2)||sh("/usr/sbin/networksetup -listallhardwareports | /usr/bin/grep -A1 'Hardware Port: Thunderbolt [0-9]' | /usr/bin/grep -qx 'Device: %s'",IF[i]))die("That is not a Thunderbolt port of this Mac.");
 char*e;double link=strtod(v[3],&e);if(*e||!(link>=1&&link<=200))die("Unknown connection speed.");if(!strcmp(IF[0],IF[1]))die("Both ends are the same port.");
 int lk=open("/var/run/sz-cable-test.lock",O_CREAT|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);if(lk<0||flock(lk,LOCK_EX|LOCK_NB))die("Another cable test is already running.");
 struct ifreq q={0};strlcpy(q.ifr_name,IF[0],16);int so=socket(AF_INET,SOCK_DGRAM,0);ioctl(so,SIOCGIFMTU,&q);omtu=q.ifr_mtu;if(omtu<1280||omtu>9000)omtu=1500;
 int br[2],p[2];for(int i=0;i<2;i++)br[i]=!sh("/sbin/ifconfig bridge0 2>/dev/null | /usr/bin/grep -q 'member: %s '",IF[i]);
 if(pipe(p))die("Could not start.");pid_t kid=fork();if(kid<0)die("Could not start.");if(!kid){close(p[1]);close(lk);close(sock);for(int i=0;i<3;i++){close(i);open("/dev/null",O_RDWR);}cleaner(p[0],br);}close(p[0]);fcntl(p[1],F_SETFD,FD_CLOEXEC);
 say("{\"t\":\"phase\",\"phase\":\"prepare\"}");
 for(int i=0;i<2;i++){if(br[i])sh("/sbin/ifconfig bridge0 deletem %s",IF[i]);sh("/sbin/ifconfig %s inet %s/30 up; /sbin/ifconfig %s mtu 65518",IF[i],IP[i],IF[i]);}
 for(int k=0;k<20&&(inactive(IF[0])||inactive(IF[1]));k++)usleep(400000);sleep(1);tick();if(inactive(IF[0])||inactive(IF[1]))die("The link between the two ports did not come up.");
 ioctl(so,SIOCGIFMTU,&q);flen=q.ifr_mtu;for(int d=0;d<2;d++){frame[d]=malloc(flen);for(int i=0;i<flen;i++)frame[d][i]=arc4random();mac(IF[1-d],frame[d]);mac(IF[d],frame[d]+6);frame[d][12]=0x88;frame[d][13]=0xb5;}
 double a=best(1,link,link,"ab"),b=best(2,link,link,"ba"),m=a>b?a:b;if(m>0)best(3,m,link,"both");
 say("{\"t\":\"phase\",\"phase\":\"check\"}");struct R k=trial(a>0||m<=0?1:2,m>0&&m/2<8?m/2:8,3,1);say("{\"t\":\"check\",\"gb\":%.1f,\"bad\":%llu,\"frames\":%llu,\"skipped\":%u}",k.by/1e9,k.bad,k.n,k.drop);
 cpu();say("{\"t\":\"mac\",\"slow\":%d,\"late\":%u}",slow,late);say("{\"t\":\"done\"}");return 0;}
