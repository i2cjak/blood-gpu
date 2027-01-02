"""Compares getaddrinfo of tools/gen_process.py with glibc's on this host.
tools/gen_process.py --test starts it under bwrap with an /etc/hosts, resolv.conf and nsswitch.conf of its own.
For addresses and /etc/hosts glibc may read files only, so neither side sends anything. For name servers
both ask the ones of this file, on 127.0.0.x of a network that has nothing else. No port below 1024 can be
had there, so the copy tested here is made with PORT, and may differ from the one in the header in that only."""
import ctypes as C,os,random,select,socket,struct,subprocess,sys,tempfile,threading,time
HERE=os.path.dirname(os.path.abspath(__file__));BASE=os.path.join(os.path.dirname(HERE),'build')
class Info(C.Structure):pass
Info._fields_=[('flags',C.c_int),('family',C.c_int),('type',C.c_int),('protocol',C.c_int),('size',C.c_uint),('at',C.c_void_p),('name',C.c_void_p),('next',C.POINTER(Info))]
HOSTS=b"""# a comment with many
127.0.0.1 localhost many
127.0.1.1	desk.example  desk DESK2 #not
::1     ip6-localhost ip6-loopback both
127.0.0.1 both
10.1.2.3 many
93.184.216.34 many
169.254.3.4 many
2001:db8::5 many MaNy
fe80::1 many link
fec0::1 many
fc00::1 many
2002:102:304::1 many
2001:0:1::1 many
::ffff:1.2.3.4 many mapped
::1.2.3.4 many
10.1.2.3 many
1.2.3 short
01.2.3.4 zero
1.2.3.4.5 long
1:2:3:4:5:6:7:8:9 long
fe80::1%lo scoped
nonsense many
 5.6.7.8 indented
10.9.9.9
10.9.9.8 dot.
10.9.9.7 half#rest tail
10.9.9.6\vvertical\fform\rreturn
10.9.9.5 """+b'n'*200+b' after\n'+b'1'*70+b' wide\n10.9.9.4 '+b' '.join(b'alias%d'%j for j in range(900))+b'\n'+b'#'*5000+b'\n10.9.9.3 last'
PORT=5353
def callers(where,name='getaddrinfo'):
    sys.path.insert(0,HERE);import process_blobs as P
    libc=C.CDLL(None);real=libc.getaddrinfo;libc.freeaddrinfo.argtypes=[C.c_void_p]
    blob=lambda n:open(os.path.join(where,n),'rb').read()
    get,free=P.own(4,blob(name)),P.own(1,blob('freeaddrinfo'))
    def read(f,release,name,service,hints):
        h=C.byref(Info(*hints)) if hints else 0;head=C.c_void_p(0x77);n=None if name is None else C.c_char_p(name);s=None if service is None else C.c_char_p(service)
        r=f(n,s,h,C.byref(head));out=[]
        if r:assert head.value in(0x77,None);return r,out
        at=C.cast(head,C.POINTER(Info))
        while at:
            i=at.contents;out.append((i.flags,i.family,i.type,i.protocol,C.string_at(i.at,i.size),i.name));at=i.next
        release(head);return r,out
    ours=lambda *a:read(lambda n,s,h,o:get(n or 0,s or 0,h,o),lambda p:free(p.value),*a)
    theirs=lambda *a:read(real,libc.freeaddrinfo,*a)
    return ours,theirs,libc
def inside(where):
    ours,theirs,_=callers(where);count=0;ends={}
    def same(name,service=None,hints=(0,0,1,0)):
        nonlocal count
        a,b=ours(name,service,hints),theirs(name,service,hints)
        # glibc may read files only here, so it calls a name unknown where ours has no server to ask.
        if b[0] in(-2,-5,-9) and a==(-3,[]):a=b
        # localhost has both addresses here, also when the file lists one.
        if b[0]==-2 and hints and hints[1]==10 and name and name.lower()==b'localhost' and a[1] and all(x[4][8:24]==b'\0'*15+b'\1' for x in a[1]):a=b
        if a!=b:wrong.append((name,service,hints,a,b))
        count+=1;ends[b[0]]=ends.get(b[0],0)+1
    wrong=[]
    names=[b'localhost',b'LocalHost',b'many',b'MANY',b'desk',b'desk.example',b'desk2',b'not',b'#not',b'both',b'ip6-localhost',b'link',b'mapped',b'short',b'zero',b'long',b'scoped',
      b'indented',b'dot',b'dot.',b'half',b'rest',b'tail',b'vertical',b'form',b'return',b'n'*200,b'n'*199,b'n'*201,b'after',b'wide',b'alias0',b'alias899',b'alias900',b'last',b'missing',b'10.9.9.9x',b'a']
    numbers=[b'127.0.0.1',b'127.1',b'0x7f.1',b'1',b'0',b'017700000001',b'4294967295',b'4294967296',b'1.2.3.4',b'1.2.3.256',b'256.1.1.1',b'1.2.65535',b'1.2.65536',b'1.16777215',b'1.16777216',b'08.1.1.1',
      b'0x.1',b'0x',b'1.2.3.4.',b'.1.2.3',b'1..2',b'1.2.3.4.5',b'1.2.3.0x4',b'1.2.3.4%lo',b'01.02.03.04',b'1.2.3.',b'0X1F.2',
      b'::',b'::1',b'1::',b':',b':::',b'1:::2',b'1::2::3',b'1:2:3:4:5:6:7:8',b'1:2:3:4:5:6:7',b'1:2:3:4:5:6:7::',b'::2:3:4:5:6:7:8',b'1:2:3:4::5:6:7:8',b'1:2:3:4:5:6:7:8:9',b'12345::',b'00001::',b'g::',
      b'::ffff:1.2.3.4',b'::1.2.3.4',b'1:2:3:4:5:6:1.2.3.4',b'1:2:3:4:5:6:7:1.2.3.4',b'::1.2.3',b'::1.2.3.04',b'::1.2.3.4.5',b'::1.2.3.4:5',b'::ffff:1.2.3.4%1',b'1:',b'1:2',b':1',b'2001:DB8::aBcD',
      b'fe80::1%lo',b'fe80::1%1',b'fe80::1%nope',b'fe80::1%',b'fe80::1%4294967295',b'fe80::1%4294967296',b'fe80::1%01',b'fe80::1%1x',b'::1%1',b'::1%lo',b'ff02::1%lo',b'ff01::1%lo',b'ff05::1%lo',b'%lo',b'fe80::1%aaaaaaaaaaaaaaaa',b'fe80::1%%']
    for name in names+numbers+[None,b'*']:
        for family in(0,2,10):same(name,None,(0,family,1,0))
        for flags in(1,4,1024,1|4|1024):same(name,None,(flags,0,1,0))
    for hints in[(0,f,t,p) for f in(0,2,10,1,-1) for t in range(-1,4) for p in(0,6,17,1,255)]:
        for name in(b'127.0.0.1',b'localhost',None):
            for service in(None,b'80',b'*'):same(name,service,hints)
    for service in(b'0',b'65535',b'65536',b'70000',b'0080',b'*'):
        for flags in(0,1,1024):
            for name in(None,b'1.2.3.4',b'many'):same(name,service,(flags,0,1,0))
    for service in(b'x',b'80x',b'',b'-'):same(b'1.2.3.4',service,(1024,0,1,0))
    for name in(b'127.0.0.1',b'::1',b'localhost',b'both',b'many',b'six',b'missing',None):
        for service in(None,b'80',b'0'):same(name,service,None)
    rnd=random.Random(5)
    for turn in range(40000):
        if turn%2:name=b'.'.join(b'%d'%rnd.choice((0,1,9,255,256,65535,rnd.randrange(2**32))) if rnd.random()<.8 else rnd.choice((b'0x1f',b'010',b'09',b'',b'00',b'0xfg')) for _ in range(rnd.randrange(1,6)))
        else:
            name=b':'.join(rnd.choice((b'',b'1',b'ffff',b'0',b'ab',b'12345',b'0001',b'1.2.3.4')) if rnd.random()<.25 else b'%x'%rnd.randrange(65536) for _ in range(rnd.randrange(2,10)))
        same(name,None,(4,rnd.choice((0,0,2,10)),1,0))
    # Addresses of every scope in a random order: a list, sorted. Two IPv4 addresses on one of our own
    # subnets would differ: glibc asks the interfaces for the mask and puts the nearer one first.
    pool=[b'127.0.0.1',b'10.0.0.1',b'192.168.1.9',b'8.8.8.8',b'169.254.0.9',b'224.0.0.1',b'0.0.0.0',b'255.255.255.255',b'::1',b'::',b'fe80::9',b'fec0::9',b'fc00::9',b'fd12::1',
      b'2001:db8::1',b'2001:4860::8',b'2600::1',b'2001::1',b'2002:808:808::1',b'::8.8.8.8',b'::ffff:8.8.8.8',b'ff02::1',b'ff0e::1',b'64:ff9b::1']
    for _ in range(300):
        open('/etc/hosts','wb').write(b''.join(x+b' pick\n' for x in rnd.sample(pool,rnd.randrange(1,9))));same(b'pick')
    files,maps=(lambda:len(os.listdir('/proc/self/fd'))),(lambda:open('/proc/self/maps').read().count('\n'))
    before=files(),maps()
    for _ in range(200):
        for n in(b'pick',b'none',b'1.2.3.4',b'fe80::1%lo'):ours(n,None,(0,0,1,0))
    assert (files(),maps())==before
    # What differs from glibc on purpose.
    for text in(b'',None):
        if text is None:os.chmod('/etc/hosts',0)
        else:open('/etc/hosts','wb').write(text)
        for n in(b'localhost',b'localhost.',b'a.LOCALHOST',b'a.b.localhost.'):
            r,l=ours(n,None,(0,0,1,0));assert r==0 and sorted(x[1] for x in l)==[2,10],(n,r,l)
            r,l=ours(n,None,(0,2,1,0));assert r==0 and [x[4][4:8] for x in l]==[b'\x7f\0\0\1'],(n,r,l)
        for n in(b'notlocalhost',b'localhost.x',b'example.com'):assert ours(n,None,(0,0,1,0))==(-3,[]),n
    os.chmod('/etc/hosts',0o600)
    open('/etc/hosts','wb').write(b'10.0.0.1 x\n'*2048);r,l=ours(b'x',None,(0,0,1,0));assert r==0 and len(l)==2048,(r,len(l))
    open('/etc/hosts','wb').write(b'10.0.0.1 x\n'*2049);assert ours(b'x',None,(0,0,1,0))==(-10,[])
    assert ours(b'',None,(0,0,1,0))==(-2,[]) and ours(b'1.2.3.4',b'http',(0,0,1,0))==(-8,[]) and ours(b'1.2.3.4',None,(2,0,1,0))==(-1,[])
    for w in wrong[:12]:print(str(w)[:300])
    print(f'getaddrinfo: {count} compared with glibc, {len(wrong)} wrong, glibc ended with {dict(sorted(ends.items()))}');return bool(wrong)
def packed(name):return b''.join(bytes([len(x)])+x for x in name.split(b'.') if x)+b'\0'
A,CNAME,AAAA=1,5,28
def record(kind,data,owner=b'\xc0\x0c',ttl=60,cls=1):return owner+struct.pack('>HHIH',kind,cls,ttl,len(data))+data
def reply(q,records=(),code=0,flags=0x8180,question=None,ident=None):
    at=12
    while q[at]:at+=q[at]+1
    return struct.pack('>HHHHHH',ident if ident is not None else q[0]<<8|q[1],flags|code,1,len(records),0,0)+(question or q[12:at+5])+b''.join(records)
four=lambda *a:[record(A,bytes(x)) for x in a];six=lambda *a:[record(AAAA,socket.inet_pton(10,x)) for x in a]
def both(q,t):return [reply(q,four((10,1,0,1),(10,1,0,2)) if t==A else six('2001:db8::1:1'))]
def chain(q,t): # alias -> next.test -> last.test
    last=record(A,bytes((10,2,0,1)),packed(b'last.test')) if t==A else record(AAAA,bytes(15)+b'\7',packed(b'LAST.test'))
    return [reply(q,[record(CNAME,packed(b'next.test')),record(CNAME,packed(b'last.TEST'),packed(b'next.test')),last])]
def answer(name,t,q,tcp,server):
    """The messages a server sends, or None for silence."""
    n=name.split(b'.')[0]
    if n==b'both':return both(q,t)
    if n==b'four':return [reply(q,four((10,3,0,1)) if t==A else ())]
    if n==b'six':return [reply(q,six('2001:db8::6') if t==AAAA else ())]
    if n==b'empty':return [reply(q)]
    if n==b'chain':return chain(q,t)
    if n==b'turned':return [reply(q,[record(A,bytes((10,9,9,9)),packed(b'next.test')),record(CNAME,packed(b'next.test'))] if t==A else ())]
    if n==b'nowhere':return [reply(q,[record(CNAME,packed(b'next.test'))])]
    if n==b'circle':return [reply(q,[record(CNAME,b'\xc0\x0c')])]
    if n==b'jump':return [reply(q,[record(A,bytes(4),bytes([0xc0,12+len(packed(name))+4]))])] # an owner that points to itself
    if n==b'ahead':return [reply(q,[record(A,bytes(4),b'\xff\xff')])]
    if n==b'stranger':return [reply(q,[record(A,bytes((6,6,6,6)),packed(b'evil.test'))]+(four((10,4,0,1)) if t==A else []))]
    if n==b'chaos':return [reply(q,[record(t,bytes(4 if t==A else 16),cls=3)])]
    if n==b'short':return [reply(q,[record(A,b'\1\2\3')] if t==A else ())]
    if n==b'fake': # another id, another question, then the answer
        return [reply(q,four((6,6,6,6)),ident=(q[0]<<8|q[1])^1),reply(q,four((6,6,6,6)),question=packed(b'other.test')+q[-4:]),reply(q,four((6,6,6,6)),flags=0x0100),*both(q,t)]
    if n==b'many':return [reply(q,[record(A,bytes((10,5,j>>8,j&255))) for j in range(25)] if t==A else ())]
    if n in(b'cut',b'cutshort',b'cutslow'):
        if not tcp:return [reply(q,four((6,6,6,6)) if t==A else (),flags=0x8380)]
        return None if n==b'cutslow' else [reply(q,[record(A,bytes((10,6,j>>8,j&255))) for j in range(700)] if t==A else ())][0:1 if n==b'cut' else 0]
    if n in(b'fail',b'refuse',b'never',b'format'):return [reply(q,code={b'fail':2,b'refuse':5,b'never':4,b'format':1}[n])]
    if n==b'half':return both(q,t) if t==A else [reply(q,code=2)]
    if n==b'later':return [reply(q,code=2)] if server==1 else both(q,t)
    if n==b'silent':return None
    if n==b'deaf':return None if server==1 else both(q,t)
    if n==b'onlyfour':return both(q,t) if t==A else None
    if n==b'fuzz':return [FUZZ(q,t)]
    return [reply(q,code=3)]
LOG=[];FUZZ=None
def serve():
    us=[];ts=[]
    for j in(1,2,3):
        u=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);u.bind((f'127.0.0.{j}',PORT));us.append(u)
        t=socket.socket();t.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);t.bind((f'127.0.0.{j}',PORT));t.listen(64);ts.append(t)
    def ask(q,tcp,server):
        at=12;name=[]
        while q[at]:name.append(q[at+1:at+1+q[at]]);at+=q[at]+1
        name=b'.'.join(name).lower();t=q[at+1]<<8|q[at+2];LOG.append((name,t,tcp,server));return answer(name,t,q,tcp,server)
    def stream(c,server):
        with c:
            c.settimeout(10)
            try:
                while True:
                    h=c.recv(2,socket.MSG_WAITALL)
                    if len(h)<2:return
                    out=ask(c.recv(h[0]<<8|h[1],socket.MSG_WAITALL),True,server)
                    if out is None:time.sleep(1.5);return
                    if not out:return
                    data=b''.join(struct.pack('>H',len(m))+m for m in out)
                    for k in range(0,len(data),1000):c.sendall(data[k:k+1000]) # in pieces
            except OSError:pass
    def loop():
        while True:
            for x in select.select(us+ts,[],[])[0]:
                if x in us:
                    q,who=x.recvfrom(4096);j=us.index(x)
                    for m in ask(q,False,j+1) or():x.sendto(m,who)
                else:threading.Thread(target=stream,args=(x.accept()[0],ts.index(x)+1),daemon=True).start()
    threading.Thread(target=loop,daemon=True).start()
def asking(where):
    global FUZZ
    ours,theirs,libc=callers(where,'moved');libc.__res_state.restype=C.c_void_p;serve();wrong=[];count=0;ends={}
    def conf(text):
        open('/etc/resolv.conf','w').write(text);libc.__res_init();at=libc.__res_state()
        for j in range(3):C.c_ushort.from_address(at+20+16*j+2).value=socket.htons(PORT)
    def one(f,name,family):
        LOG.clear();r=f(name,None,(0,family,1,0));return r,list(LOG)
    def same(name,family=0,log=True):
        nonlocal count
        a,b=one(ours,name,family),one(theirs,name,family);count+=1
        if a[0]==(-5,[]) and b[0]==(-2,[]):a=b[0],a[1] # std calls both NotFound
        ends[b[0][0]]=ends.get(b[0][0],0)+1
        if a[0]!=b[0] or(log and a[1]!=b[1]):wrong.append((name,family,conf.now,a,b))
    def using(text):conf.now=text;conf(text)
    one_server='nameserver 127.0.0.1\n';quick='options timeout:1 attempts:1\n'
    using(one_server+'search .\n'+quick)
    for n in(b'both',b'four',b'six',b'empty',b'chain',b'turned',b'nowhere',b'circle',b'stranger',b'many',b'none',b'fail',b'refuse',b'never',b'half'):
        for family in(0,2,10):same(n+b'.test',family)
    for n in(b'both.test.',b'BOTH.Test',b'both..test',b'.both',b'x'*63+b'.test',b'x'*64+b'.test',b'.'.join([b'x'*49]*5)+b'.ab',b'.'.join([b'x'*49]*5)+b'.abcd',b'a_b.test',b'1.2.3.256'):same(n)
    for text in('search one.test two.test\n','domain one.test\n','search one.test\ndomain two.test extra.test\n','domain one.test\nsearch  two.test\tthree.test \n','search a.test b.test c.test d.test e.test f.test\n',
      'search one.test\noptions ndots:2\n','search one.test\noptions ndots:0\n','search one.test\noptions ndots:1 ndots:3\n','# search x.test\n;search y.test\nsearch one.test\n','search\n','','search . one.test\n','search one.test .\n'):
        using(one_server+text+quick)
        for n in(b'both',b'none',b'refuse',b'never',b'none.test',b'none.a.test',b'none.a.b.test',b'none.test.',b'empty',b'empty.test',b'fail',b'four.test',b'refuse.test'):same(n)
    for text in('nameserver 127.0.0.1\nnameserver 127.0.0.2\n','nameserver 127.0.0.2\nnameserver 127.0.0.1\n','nameserver 127.0.0.1 # one\n nameserver 127.0.0.2\nnameserver\t127.0.0.3\n','nameserver nonsense\nnameserver 127.0.0.2\n',
      'nameserver 127.0.0.1\nnameserver 127.0.0.2\nnameserver 127.0.0.3\nnameserver 127.0.0.4\n','nameserver 127.0.0.9\nnameserver 127.0.0.2\n',''):
        using(text+'search .\n'+quick)
        for n in(b'later.test',b'both.test',b'refuse.test',b'none.test'):same(n)
    # Where ours is stricter than glibc, or asks less often.
    using(one_server+'search .\n'+quick)
    def is_(name,want,family=0):
        r,l=ours(name,None,(0,family,1,0));got=r or [socket.inet_ntop(x[1],x[4][4:8] if x[1]==2 else x[4][8:24]) for x in l]
        if got!=want:wrong.append((name,family,got,want))
    for n in(b'jump',b'ahead',b'short',b'format'):is_(n+b'.test',-4)
    for family in(0,2,10):is_(b'cutshort.test',-3,family)
    is_(b'cutslow.test.',-3);is_(b'chaos.test',-5);is_(b'.',-2)
    is_(b'fake.test',['10.1.0.1','10.1.0.2'],2);is_(b'fake.test',['2001:db8::1:1'],10)
    for family in(0,2,10):same(b'cut.test',family,False)
    is_(b'cut.test',[f'10.6.{j>>8}.{j&255}' for j in range(700)],2)
    using(one_server+'search '+' '.join(f'd{j}.test' for j in range(30))+'\n'+quick);LOG.clear();is_(b'none',-2);assert [x[0] for x in LOG[::2]]==[b'none.d%d.test'%j for j in range(30)]+[b'none'],LOG
    # A server that says nothing: the next one is asked when the time is over.
    times=[]
    for text,names in((one_server+'nameserver 127.0.0.2\n',(b'deaf.test.',)),(one_server,(b'silent.test.',b'onlyfour.test.'))):
        using(text+quick)
        for n in names:
            start=time.monotonic();a=ours(n,None,(0,0,1,0));times.append(time.monotonic()-start)
            b=theirs(n,None,(0,0,1,0));count+=1
            if a!=b:wrong.append((n,conf.now,a,b))
    assert all(.9<x<2.3 for x in times),times
    using(one_server+'search .\noptions attempts:3 timeout:0\n');LOG.clear();start=time.monotonic()
    assert ours(b'silent.test',None,(0,2,1,0))==(-3,[]) and len(LOG)==3 and time.monotonic()-start>2.9,LOG
    using(one_server+'search .\noptions use-vc\n');LOG.clear();assert ours(b'both.test',None,(0,0,1,0))[0]==0 and all(x[2] for x in LOG),LOG
    # Damaged answers: ours has to end, in time and within its memory, and finds no address that glibc does not. glibc
    # keeps what lies in front of the damage, ours drops the whole message, but uses the other one.
    using(one_server+'search .\noptions timeout:1 attempts:1\n');rnd=random.Random(7);found=0;before=len(os.listdir('/proc/self/fd')),open('/proc/self/maps').read().count('\n')
    for turn in range(1500):
        seed=rnd.randrange(1<<30)
        def FUZZ(q,t,seed=seed):
            x=random.Random(seed*2+(t==A));m=bytearray((chain if x.random()<.5 else both)(q,t)[0]);start=len(q) # what is in front of the records stays whole
            for _ in range(x.randrange(1,4)):
                k=x.randrange(start,len(m));what=x.randrange(4)
                if what==0:m[k]=x.randrange(256)
                elif what==1:m[k]=x.choice((0,0xc0,0xff,63,64))
                elif what==2:m=m[:k+1]
                else:m[6]=0;m[7]=x.randrange(40)
            return bytes(m)
        had=set(os.listdir('/proc/self/fd'));start=time.monotonic();a=ours(b'fuzz.test',None,(0,0,1,0));more=set(os.listdir('/proc/self/fd'))-had
        assert not more,(seed,more)
        assert time.monotonic()-start<.5,(seed,a)
        assert a[0] in(0,-2,-3,-4,-5),(seed,a)
        if a[0]==0:
            b=theirs(b'fuzz.test',None,(0,0,1,0));found+=1
            if b[0]==0 and not set(a[1])<=set(b[1]):wrong.append((seed,a,b))
    after=len(os.listdir('/proc/self/fd')),open('/proc/self/maps').read().count('\n');assert found>100 and after[1]<before[1]+20,(found,before,after) # 1500 calls
    for w in wrong[:12]:print(str(w)[:400])
    print(f'getaddrinfo: {count} names asked of name servers as glibc does, {len(wrong)} wrong, glibc ended with {dict(sorted(ends.items()))}');return bool(wrong)
def run(blobs,moved):
    os.makedirs(BASE,exist_ok=True);bad=0
    with tempfile.TemporaryDirectory(dir=BASE) as d:
        for n in('getaddrinfo','freeaddrinfo'):open(os.path.join(d,n),'wb').write(blobs[n][1])
        # The port is two bytes in one instruction, in the order of the network.
        ours,test=blobs['getaddrinfo'][1],moved(PORT);at=[j for j in range(len(ours)) if ours[j]!=test[j]] if len(ours)==len(test) else None
        if not at or ours[at[0]:at[-1]+1]!=(53).to_bytes(2,'big')or test[at[0]:at[-1]+1]!=PORT.to_bytes(2,'big'):sys.exit(f'the copy with another port differs in more than the port: {at}')
        open(os.path.join(d,'moved'),'wb').write(test)
        going=[]
        for j,(net,sources,mode) in enumerate((([],'files',[]),(['--unshare-net'],'files',[]),(['--unshare-net'],'files dns',['dns']))):
            h,c,v=(os.path.join(d,x+str(j)) for x in('hosts','nsswitch','resolv'));open(h,'wb').write(HOSTS);open(c,'w').write(f'hosts: {sources}\n');open(v,'w').write('nameserver 255.255.255.255\n') # which the kernel refuses to send to
            going.append(subprocess.Popen(['bwrap','--ro-bind','/','/','--dev','/dev','--proc','/proc','--die-with-parent','--bind',h,'/etc/hosts','--ro-bind',c,'/etc/nsswitch.conf','--bind',v,os.path.realpath('/etc/resolv.conf'),*net,sys.executable,os.path.abspath(__file__),d,*mode]))
        for p in going:bad|=p.wait(timeout=100)
    if bad:sys.exit('getaddrinfo differs from glibc')
if __name__=='__main__':sys.exit((asking if len(sys.argv)>2 else inside)(sys.argv[1]))
