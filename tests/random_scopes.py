#!/usr/bin/env python3
"""Random functions with shadowing, blocks, loops, match arms and closures against an evaluator that
shares nothing with the compiler. It finds what a comparison with an older build of the compiler
cannot: a value that was always wrong. The seeds are fixed, so a failure can be repeated.

With --oracle N, Blood 0.0.26 gets a sample too: up to N small programs and as many long ones. It has to
agree with the evaluator. Blood rejects some of the long programs with "BIR ownership rule UseUninit"
although every variable in them has a value: 47 of 120 in one set of long programs and 5 of 12 in
another, but none of about 850 small ones. Of the 20 long ones made here it rejects 9. The cause is not known. A size limit inside Blood is only a
guess. The numbers are printed so that a rise is noticed; a small program rejected is a failure."""
import argparse
import random
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def program(seed, size):
    """Statements in a function of two arguments, called twice."""
    R=random.Random(seed)
    names=[f'v{i}' for i in range(R.choice((2,3,5,30,150)))]
    out=[]
    def ex(sc): 
        a=R.choice(sc) if sc else '3';b=R.choice(sc[:3] or ['1']) if R.random()<.5 else str(R.randrange(1,9))
        return f'({a} + {b}) % 1009'
    def block(sc,ind,depth,n,loop=False):
        p='    '*ind;sc=list(sc)
        for _ in range(n):
            w=R.random()
            if w<.42 or not sc:
                x=R.choice(names);out.append(f'{p}let {x}: u64 = {ex(sc)}');sc.append(x) if x not in sc else None
            elif w<.55:out.append(f'{p}{R.choice(sc)} = {ex(sc)}')
            elif w<.65 and depth<4:
                out.append(f'{p}if {R.choice(sc)} > {R.randrange(500)} {{');block(sc,ind+1,depth+1,R.randrange(1,9),loop);out.append(p+'}')
            elif w<.72 and depth<4:
                x=R.choice(names);out.append(f'{p}for {x} in 0..{R.randrange(1,4)} {{');block(sc+[x] if x not in sc else sc,ind+1,depth+1,R.randrange(1,7),True)
                if R.random()<.4:out.append(p+'} else {');block(sc,ind+1,depth+1,R.randrange(1,5),loop)
                out.append(p+'}')
            elif w<.745 and depth<4:
                x,y=R.choice(names),R.choice(names);z=R.choice(sc);out.append(f'{p}let {y}: u64 = match pick({z}) {{ .Some({x}) if {x} > {R.choice(sc)} => {x} + {R.choice(sc)}, .Some({x}) => {x} * 2, .None => {R.choice(sc)} }} % 1009');sc.append(y) if y not in sc else None
            elif w<.765 and depth<4:
                out.append(p+'{');block(sc,ind+1,depth+1,R.randrange(2,9),loop);out.append(p+'}')
            elif w<.79:
                x=R.choice(names);out.append(f'{p}let .Some({x}) = pick({R.choice(sc)}) else {{ return {ex(sc)} }}');sc.append(x) if x not in sc else None
            elif w<.85:
                x=R.choice(names);c=R.choice(sc);out.append(f'{p}{R.choice(sc)} = run(|{x}: u64| {x} * 2 + {c if c!=x else 5})')
            elif w<.92:
                a,b=R.choice(sc),R.choice(sc);out.append(f'{p}total = total + "${a}-${{{b}}}".len()')
            elif w<.94 and loop:out.append(f'{p}if {R.choice(sc)} > {R.randrange(1009)} {{ {R.choice(("break","continue"))} }}')
            elif w<.95:out.append(f'{p}if {R.choice(sc)} == {R.randrange(1009)} {{ return {R.choice(sc)} }}')
            else:out.append(f'{p}total = (total * 3 + {R.choice(sc)}) % 1009')
    block(['a','b'],1,0,size)
    d='    defer { note(1) }\n' if R.random()<.3 else ''
    return 'fn note(x: u64) { }\nfn pick(x: u64) -> Option<u64> { if x % 11 == 3 { return Option.None }\n    Option.Some(x + 1) }\nfn run(f: (u64) -> u64) -> u64 { f(4) % 1009 }\nfn work(p: u64, q: u64) -> u64 {\n    let a: u64 = p\n    let b: u64 = q\n    let total: u64 = 0\n'+d+'\n'.join(out)+'\n    total\n}\nfn main() -> u8 { ((work(3, 5) + work(700, 41)) % 251).to_u8() }\n'


class Ret(Exception):pass
class Break(Exception):pass
class Continue(Exception):pass
def pick(x):return None if x%11==3 else x+1
def body(text):
    L=text.split('\n');s=next(i for i,l in enumerate(L) if l.startswith('fn work'))+1
    e=next(i for i,l in enumerate(L) if l.startswith('fn main'))-1
    return L[s:e]
def work(B,p,q):
    env=[{'p':p,'q':q}]
    def look(n):
        for f in reversed(env):
            if n in f:return f
        raise KeyError(n)
    def val(t):t=t.strip();return int(t) if t.isdigit() else look(t)[t]
    def ex(t):
        m=re.fullmatch(r'\((\w+) \+ (\w+)\) % 1009',t)
        return (val(m[1])+val(m[2]))%1009 if m else val(t)
    def end(i):
        d=0
        while 1:
            s=re.sub(r'"[^"]*"','',B[i]);d+=s.count('{')-s.count('}')
            if d==0:return i
            i+=1
    def run(i,n):
        while i<n:
            l=B[i].strip()
            if not l or l.startswith('defer'):i+=1;continue
            if m:=re.fullmatch(r'let (\w+): u64 = match pick\((\w+)\) \{ \.Some\((\w+)\) if \w+ > (\w+) => \w+ \+ (\w+), \.Some\(\w+\) => \w+ \* 2, \.None => (\w+) \} % 1009',l):
                r=pick(val(m[2]))
                if r is None:v=val(m[6])
                else:
                    env.append({m[3]:r});v=r+val(m[5]) if r>val(m[4]) else r*2;env.pop()
                env[-1][m[1]]=v%1009
            elif m:=re.fullmatch(r'let \.Some\((\w+)\) = pick\((\w+)\) else \{ return (.*) \}',l):
                r=pick(val(m[2]))
                if r is None:raise Ret(ex(m[3]))
                env[-1][m[1]]=r
            elif m:=re.fullmatch(r'let (\w+): u64 = (.*)',l):env[-1][m[1]]=ex(m[2])
            elif m:=re.fullmatch(r'(\w+) = run\(\|(\w+): u64\| \w+ \* 2 \+ (\w+)\)',l):v=(8+val(m[3]))%1009;look(m[1])[m[1]]=v
            elif m:=re.fullmatch(r'total = total \+ "\$(\w+)-\$\{(\w+)\}"\.len\(\)',l):v=len(f'{val(m[1])}-{val(m[2])}');look('total')['total']+=v
            elif m:=re.fullmatch(r'total = \(total \* 3 \+ (\w+)\) % 1009',l):f=look('total');f['total']=(f['total']*3+val(m[1]))%1009
            elif m:=re.fullmatch(r'if (\w+) == (\d+) \{ return (\w+) \}',l):
                if val(m[1])==int(m[2]):raise Ret(val(m[3]))
            elif m:=re.fullmatch(r'if (\w+) > (\d+) \{',l):
                j=end(i)
                if val(m[1])>int(m[2]):env.append({});run(i+1,j);env.pop()
                i=j
            elif m:=re.fullmatch(r'for (\w+) in 0\.\.(\d+) \{',l):
                j=end(i);other=next((q for q in range(i+1,j) if B[q]==B[i][:len(B[i])-len(B[i].lstrip())]+'} else {'),j)
                size=len(env)
                for k in range(int(m[2])):
                    env.append({m[1]:k})
                    try:run(i+1,other)
                    except Continue:pass
                    except Break:break
                    finally:del env[size:]
                else:
                    env.append({});run(other+1,j);env.pop()
                i=j
            elif m:=re.fullmatch(r'if (\w+) > (\d+) \{ (break|continue) \}',l):
                if val(m[1])>int(m[2]):raise Break if m[3]=='break' else Continue
            elif l=='{':j=end(i);env.append({});run(i+1,j);env.pop();i=j
            elif m:=re.fullmatch(r'(\w+) = (.*)',l):v=ex(m[2]);look(m[1])[m[1]]=v
            elif re.fullmatch(r'\w+',l):raise Ret(val(l))
            else:raise SystemExit('unknown line: '+l)
            i+=1
    try:run(0,len(B))
    except Ret as r:return r.args[0]
def value(text):B=body(text);return (work(B,3,5)+work(B,700,41))%251


def assigns_loop_variable(text):
    env = [{}]
    for line in body(text):
        line = line.strip()
        if m := re.match(r"for (\w+) in", line):
            env.append({m[1]: True})
        elif m := re.match(r"let (?:\.Some\()?(\w+)", line):
            env[-1][m[1]] = False
        elif line == "}":
            env.pop()
        elif line == "} else {":
            env[-1] = {}
        elif line.endswith("{"):
            env.append({})
        elif m := re.match(r"(\w+) = ", line):
            if next((e[m[1]] for e in reversed(env) if m[1] in e), False):
                return True
    return False


parser = argparse.ArgumentParser()
parser.add_argument("--gpu", default="build/blood-gpu")
parser.add_argument("--small", type=int, default=600)
parser.add_argument("--long", type=int, default=20)
parser.add_argument("--oracle", type=int, default=0, help="also compare this many small and long programs with Blood")
args = parser.parse_args()
Path("build").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir="build") as name:
    work_dir = Path(name).resolve()
    texts = [program(k, (3, 5, 8, 14)[k % 4]) for k in range(args.small)]
    texts += [program(10**6 + k, (160, 300, 450)[k % 3]) for k in range(args.long)]
    for k, text in enumerate(texts):
        (work_dir / f"{k}.blood").write_text(text)
    lines = "".join(f"{work_dir}/{k}\t{work_dir}/{k}.blood\n" for k in range(len(texts)))
    subprocess.run([Path(args.gpu).resolve(), "--server"], input=lines, text=True, capture_output=True)
    bad = []
    for k, text in enumerate(texts):
        exe = work_dir / str(k)
        want = value(text)
        try:
            got = subprocess.run([exe], timeout=10).returncode if exe.exists() else "refused"
        except subprocess.TimeoutExpired:
            got = "no end"
        if got != want:
            bad.append((len(text), k, want, got))
    for _, k, want, got in sorted(bad)[:3]:
        print(f"FAIL program {k}: expected {want}, got {got}\n{texts[k]}")
    writes = sum(assigns_loop_variable(x) for x in texts)
    print(f"{len(texts)} random programs, {writes} write a loop variable, {len(bad)} wrong")

if args.oracle:
    sys.path.insert(0, ".")
    import verify

    def blood(text):
        with tempfile.TemporaryDirectory(dir="build") as name:
            folder = Path(name)
            verify.package(folder, {"main.blood": text.encode()})
            p = verify.run(verify.oracle("main"), folder, False)
            if p.returncode:
                return "UseUninit" if b"UseUninit" in p.stderr + p.stdout else "rejected"
            return verify.run([str(folder / "cpu_dev")], folder, False).returncode

    for kind, some in (("small", texts[:args.small][:args.oracle]), ("long", texts[args.small:][:args.oracle])):
        with ThreadPoolExecutor(6) as pool:
            got = list(pool.map(blood, some))
        differ = sum(isinstance(g, int) and g != value(t) for g, t in zip(got, some))
        unset, other = got.count("UseUninit"), got.count("rejected")
        print(f"Blood, {kind}: {len(some)} programs, {unset} rejected with UseUninit, {other} for another reason, {differ} differ")
        if differ or other or (unset and kind == "small"):
            bad.append(kind)
raise SystemExit(bool(bad))
