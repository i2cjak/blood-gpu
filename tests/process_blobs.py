"""Runs the machine code of tools/gen_process.py on this host next to glibc and compares every result.
Start it with: python3 tools/gen_process.py --check --test"""
import ctypes as C,fcntl,mmap,os,pty,random,signal,struct,tempfile
libc=C.CDLL(None,use_errno=True);keep=[]
def own(n,blob):
    m=mmap.mmap(-1,max(len(blob),4096),prot=7);m.write(blob);keep.append(m)
    f=C.CFUNCTYPE(C.c_long,C.c_void_p,C.c_void_p)(C.addressof(C.c_char.from_buffer(m)))
    def call(*a):
        assert len(a)==n
        words=(C.c_long*n)(*[(C.cast(x,C.c_void_p).value or 0) if not isinstance(x,int) else x for x in reversed(a)])
        return -f(words,C.c_void_p.in_dll(libc,'environ'))
    return call
def strings(l):return (C.c_char_p*(len(l)+1))(*[x.encode() for x in l],None)
class Actions(C.Structure):_fields_=[('w',C.c_ulong*12)]
class Attrs(C.Structure):_fields_=[('w',C.c_ulong*48)]
class Set(C.Structure):_fields_=[('w',C.c_ulong*16)]
class Action(C.Structure):_fields_=[('handler',C.c_ulong),('mask',C.c_ulong*16),('flags',C.c_int),('pad',C.c_int),('restorer',C.c_ulong)]
def run(blobs):
    mine={c:own(*x) for c,x in blobs.items()};count=0
    def g(name):
        f=getattr(libc,name);f.restype=C.c_int
        def call(*a):return f(*[x if not isinstance(x,int) or x<2**31 else C.c_ulong(x) for x in a])
        return call
    glibc={c:g(c) for c in blobs}
    def spawn(fn,path,argv,envp,todo,attr):
        """(codes of the calls, error, output, how it ended)"""
        P='posix_spawn_file_actions_';A='posix_spawnattr_';codes=[];r,w=os.pipe()
        acts=Actions();at=Attrs();C.memset(C.byref(acts),0xee,96);C.memset(C.byref(at),0xee,384)
        codes.append(fn[P+'init'](C.byref(acts)));codes.append(fn[P+'adddup2'](C.byref(acts),w,1))
        for t in todo:
            if t[0]=='open':codes.append(fn[P+'addopen'](C.byref(acts),t[1],C.c_char_p(t[2].encode()),t[3],t[4]))
            else:codes.append(fn[P+'adddup2'](C.byref(acts),t[1],t[2]))
        if attr is not None:
            flags,mask,defaults=attr;codes.append(fn[A+'init'](C.byref(at)));codes.append(fn[A+'setflags'](C.byref(at),flags))
            codes.append(fn[A+'setpgroup'](C.byref(at),0))
            s=Set();s.w[0]=mask;codes.append(fn[A+'setsigmask'](C.byref(at),C.byref(s)))
            s=Set();s.w[0]=defaults;codes.append(fn[A+'setsigdefault'](C.byref(at),C.byref(s)))
        pid=C.c_int(-7);before=signal.pthread_sigmask(0,[])
        e=fn['posix_spawnp'](C.byref(pid),C.c_char_p(path.encode()),C.byref(acts),C.byref(at) if attr is not None else 0,strings(argv),strings(envp))
        assert signal.pthread_sigmask(0,[])==before
        os.close(w);out=b''
        while x:=os.read(r,65536):out+=x
        os.close(r);end=None
        if e==0:end=os.waitpid(pid.value,0)[1]
        else:
            assert pid.value==-7
            try:os.waitpid(-1,os.WNOHANG);raise AssertionError('a child is left')
            except ChildProcessError:pass
        codes.append(fn[P+'destroy'](C.byref(acts)))
        if attr is not None:codes.append(fn[A+'destroy'](C.byref(at)))
        return codes,e,out.replace(str(pid.value).encode(),b'PID') if e==0 else out,end
    fds=lambda:sorted(os.listdir('/proc/self/fd'));maps=lambda:open('/proc/self/maps').read().count('\n')
    with tempfile.TemporaryDirectory(dir=os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),'build')) as d:
        os.mkdir(d+'/a');os.mkdir(d+'/b');open(d+'/a/tool','w').write('#!/bin/sh\necho a');open(d+'/b/tool','w').write('#!/bin/sh\necho b "$@"');os.chmod(d+'/b/tool',0o755)
        open(d+'/b/plain','w').write('echo no shebang');os.chmod(d+'/b/plain',0o755)
        W=os.O_WRONLY|os.O_CREAT|os.O_TRUNC;S=['-E','^(Sig(Blk|Ign|Cgt)|NSpgid|NSsid)','/proc/self/status']
        cases=[(p,[p,'x y',''],['A=1'],[],None) for p in('true','false','/bin/true','echo','','missing','/missing/x','/tmp','n'*255,'n'*256,'a/b','tool','plain',d+'/a/tool',d+'/b/plain')]
        cases+=[('env',['env'],e,[],None) for e in([],['A=1','B=x=y'],['PATH=/none'])]
        cases+=[('sh',['sh','-c','echo out; echo err >&2; cat'],[],t,None) for t in(
          [('open',0,'/dev/null',os.O_RDONLY,0),('dup',1,2)],[('open',0,'/etc/hostname',0,0),('open',2,d+'/err',W,0o640)],
          [('open',0,'/no/such',0,0)],[('open',0,d+'/err',0,0),('dup',1,2),('open',5,'/dev/null',1,0),('dup',5,1)],
          [('open',0,'/dev/null',0,0),('dup',77,2)],[('dup',-1,2),('open',-1,'/dev/null',0,0),('dup',1<<30,2),('dup',1,1<<30),('open',1<<30,'/dev/null',0,0),('open',0,'/dev/null',0,0)],
          [('open',0,'/dev/null',0,0),('dup',1,1)],[('open',0,'/dev/null',0,0)]+[('dup',1,2)]*3000)]
        cases+=[('grep',['grep',*S],[],[],a) for a in(None,(0,0,0),(8,0x200,0),(8,0,0),(4,0,1<<12),(2,0,0),(128,0,0),(128|2,0,0),(8|4|2|1|64,0xa00,0x1002),(0x200,0,0),(-1,0,0))]
        cases+=[('/no/such',['x'],[],[],(8|4|2,0x200,0x1000))]
        for path in(None,'','/none',d+'/a:'+d+'/b','/none:'+d+'/a:/bin',d+'/b:',d+'/a',':'+d+'/b','/bin/true:'+d+'/b','x'*5000+':'+d+'/b:/bin'):
            if path is None:os.environ.pop('PATH')
            else:os.environ['PATH']=path
            for case in cases:
                a=spawn(glibc,*case);f,m=fds(),maps();b=spawn(mine,*case)
                assert fds()==f and maps()<=m+1,(case[:2],'something is left')
                assert a==b,(path and path[:60],case[:2],case[3][:9],case[4],a,b);count+=1
        assert oct(os.stat(d+'/err').st_mode)==oct(0o100640)
        # execvpe: also a script without a first line #!, which the shell then runs.
        for f in(libc.execvpe,):f.restype=C.c_int
        def replaced(how,path,argv,envp):
            r,w=os.pipe();file,args,env=C.c_char_p(path.encode()),strings(argv),strings(envp)
            pid=os.fork()
            if not pid:
                os.dup2(w,1);C.set_errno(0)
                code=mine['execvpe'](file,args,env) if how else (libc.execvpe(file,args,env),C.get_errno())[1]
                os.write(w,b'error %d'%code);os._exit(9)
            os.close(w);out=b''
            while x:=os.read(r,65536):out+=x
            os.close(r);return out,os.waitpid(pid,0)[1]
        # execv: no search and no shell for a script without #!, and the environment of this process.
        libc.execv.restype=C.c_int;os.environ['EXECV']='as it was'
        def execs(how,path,argv):
            r,w=os.pipe();file,args=C.c_char_p(path.encode()),strings(argv);pid=os.fork()
            if not pid:
                os.dup2(w,1);C.set_errno(0);code=mine['execv'](file,args) if how else (libc.execv(file,args),C.get_errno())[1]
                os.write(w,b'error %d'%code);os._exit(9)
            os.close(w);out=b''
            while x:=os.read(r,65536):out+=x
            os.close(r);return out,os.waitpid(pid,0)[1]
        for name in('/bin/sh','sh','','/missing/x','/tmp',d+'/a/tool',d+'/b/plain'):
            for argv in(['sh','-c','echo "$0 $EXECV"; exit 5','x'],['x']if name!='/bin/sh' else ['sh','-c','']):
                a,b=(execs(how,name,argv) for how in(0,1));assert a==b,(name,argv,a,b);count+=1
                if name=='/bin/sh' and len(argv)==4:assert a==(b'x as it was\n',5<<8),a
        del os.environ['EXECV']
        for path in(None,'','/none',d+'/a:'+d+'/b','/none:'+d+'/a:/bin',d+'/b:',d+'/a',':'+d+'/b','/bin/true:'+d+'/b','x'*5000+':'+d+'/b:/bin'):
            if path is None:os.environ.pop('PATH',None)
            else:os.environ['PATH']=path
            for name in('true','echo','','missing','/missing/x','/tmp','n'*255,'n'*256,'a/b','tool','plain',d+'/a/tool',d+'/b/plain'):
                for argv in([],['x'],['x','y z','','w']):
                    if not argv and name in('true','echo'):continue
                    a,b=(replaced(how,name,argv,['A=1','PATH=/none']) for how in(0,1));assert a==b,(path and path[:60],name[:60],argv,a,b);count+=1
    # Signals: the old value, the flags and mask in the kernel, and that a handler returns.
    hits=[];handler=C.CFUNCTYPE(None,C.c_int)(hits.append);address=C.cast(handler,C.c_void_p).value
    def state(n):
        o=Action();assert glibc['sigaction'](n,0,C.byref(o))==0;return o.handler,o.mask[0],o.flags&~0x4000000
    libc.signal.restype=C.c_ulong;libc.signal.argtypes=[C.c_int,C.c_ulong]
    for n in(1,10,12,13,34,64):libc.signal(n,0)
    for n in(-1,0,1,9,10,12,13,19,32,33,34,64,65):
        for h in(0,1,address,2**64-1):
            res=[]
            for f in(libc.signal,lambda n,h:-mine['signal'](n,h-2**64 if h>>63 else h)):
                C.set_errno(0);r=[f(n,1),f(n,h)]
                r=['error' if x==2**64-1 or -4096<x<0 else x for x in r];hit=len(hits)
                if h==address and r[1]!='error':os.kill(os.getpid(),n);os.kill(os.getpid(),n);r.append(len(hits)-hit)
                if n in(1,10,12,13,34,64):r.append(state(n));libc.signal(n,0)
                res.append(r)
            assert res[0]==res[1],(n,h,res);count+=1
            res=[]
            for f in(lambda *a:glibc['sigaction'](*a),lambda *a:-1 if mine['sigaction'](*a) else 0):
                act=Action(h if h>>63==0 else 1,(C.c_ulong*16)(0x800),0x10000000);old=Action();r=[f(n,C.byref(act),C.byref(old)),old.handler,old.mask[0],old.flags&~0x4000000]
                old=Action();r+=[f(n,0,C.byref(old)),old.handler,old.mask[0],old.flags];hit=len(hits)
                if h==address and r[0]==0:os.kill(os.getpid(),n);r.append(len(hits)-hit)
                if n in(1,10,12,13,34,64):libc.signal(n,0)
                res.append(r)
            assert res[0]==res[1],(n,h,res);count+=1
    # raise: the handler has run when it returns.
    for n in(-1,0,1,10,12,32,33,34,64,65):
        res=[]
        for f in(getattr(libc,'raise'),lambda n:-1 if mine['raise'](n) else 0):
            if n in(1,10,12,34,64):libc.signal(n,address)
            hit=len(hits);res.append([f(n),len(hits)-hit])
            if n in(1,10,12,34,64):libc.signal(n,0)
        assert res[0]==res[1],(n,res);count+=1
    # Terminals: the modes read, the result and error, and what the kernel then holds, for a terminal each.
    rnd=random.Random(7);codes=[*range(16),*range(0x1000,0x1010)];rates=[0,50,110,9600,12345,38400,115200,4000000,2**32-1]
    def modes(f,fd):
        b=(C.c_ubyte*60)(*[0xaa]*60);return f(fd,C.byref(b)),bytes(b)
    def kernel(fd):return fcntl.ioctl(fd,0x802c542a,bytes(44))
    def error(f):
        C.set_errno(0);return lambda *a:C.get_errno() if f(*a) else 0
    get=[error(glibc['tcgetattr']),mine['tcgetattr']];put=[error(glibc['tcsetattr']),mine['tcsetattr']]
    pairs=[pty.openpty() for _ in range(2)]
    for fd in(-1,1<<30,os.open('/dev/null',os.O_RDONLY)):
        assert modes(get[0],fd)==modes(get[1],fd);b=(C.c_ubyte*60)()
        for when in range(-1,4):assert put[0](fd,when,C.byref(b))==put[1](fd,when,C.byref(b)),(fd,when);count+=1
    raw=[(C.c_ubyte*60)(*range(60)) for _ in range(2)];libc.cfmakeraw(C.byref(raw[0]));mine['cfmakeraw'](C.byref(raw[1]));assert bytes(raw[0])==bytes(raw[1])
    ends={}
    for turn in range(4000):
        fds2=[p[1] for p in pairs]
        if turn%3==0: # modes the kernel was given past glibc
            k=bytearray(kernel(fds2[0]));c=struct.unpack_from('I',k,8)[0]&~0x100f100f|rnd.choice(codes)|rnd.choice(codes)<<16
            struct.pack_into('I',k,8,c);struct.pack_into('II',k,36,rnd.choice(rates[1:-1]),rnd.choice(rates[1:-1]))
            for fd in fds2:fcntl.ioctl(fd,0x402c542b,bytes(k))
        a,b=(modes(g,fd) for g,fd in zip(get,fds2));assert a==b,(turn,a,b)
        w=list(struct.unpack('4I36B2I',a[1]))
        for _ in range(rnd.randrange(4)):
            j=rnd.randrange(8)
            if j<4:w[j]^=1<<rnd.randrange(32 if j!=2 else 12)
            elif j==4:w[5+rnd.randrange(19)]=rnd.randrange(256)
            elif j==5:w[-1]=rnd.choice(rates)
            elif j==6:w[-2]=rnd.choice(rates)
            else:w[2]=w[2]&~0x100f100f|rnd.choice(codes)|rnd.choice(codes)<<16
        data=struct.pack('4I36B2I',*w);when=rnd.randrange(3);res=[]
        for f,fd in zip(put,fds2):res.append((f(fd,when,C.byref((C.c_ubyte*60)(*data))),kernel(fd)))
        assert res[0]==res[1],(turn,w,res);count+=1;ends[res[0][0]]=ends.get(res[0][0],0)+1
    assert ends[0]>1000 and ends[22]>5,ends # EINVAL: only the size or parity was asked for, which a pseudo terminal ignores
    # Network interfaces: the flags and address of each, in the order of glibc.
    def faces(get,free):
        head=C.c_void_p();assert get(C.byref(head))==0;at=head.value;out=[]
        while at:
            to,_,flags,address=struct.unpack('QQI4xQ',C.string_at(at,32));own=None
            if address:
                own=C.string_at(address,2);family=own[0]|own[1]<<8
                own=C.string_at(address,{2:16,10:28,17:12+C.string_at(address,12)[11]}[family])
            out.append((flags,own));at=to
        free(head);return out
    libc.freeifaddrs.argtypes=[C.c_void_p];files=len(os.listdir('/proc/self/fd'))
    for _ in range(50):
        a,b=faces(libc.getifaddrs,libc.freeifaddrs),faces(mine['getifaddrs'],lambda h:mine['freeifaddrs'](h.value))
        assert a==b and len(a)>1,(a,b);count+=len(a)
    assert len(os.listdir('/proc/self/fd'))==files
    # getloadavg: the kernel renews the numbers every 5 seconds, so glibc is asked before and after.
    def load(f,n):
        b=(C.c_double*4)(-7,-7,-7,-7);r=f(C.byref(b),n);return r,bytes(b)
    libc.getloadavg.restype=C.c_int
    for n in(-1,0,1,2,3,4,1000):
        for _ in range(3):
            a,b,c=load(libc.getloadavg,n),load(lambda p,n:-mine['getloadavg'](p,n),n),load(libc.getloadavg,n)
            if a==c:break
        assert a==b==c,(n,a,b,c);count+=1
    print(f'{count} results are the same as with glibc')
