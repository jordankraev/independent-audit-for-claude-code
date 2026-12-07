import sys,json,re,random,os
sys.path.insert(0,'<bench>/run')
from parse import parse_audit,parse_list
P={p['n']:p for p in json.load(open('<bench>/prs.json'))}
CAND=json.load(open('<bench>/martian/offline/results/anthropic_claude-opus-4-5-20251101/candidates.json'))

def final_audit(n):
    a=parse_audit(open(f'A/report{n}.md').read())
    v={}
    if os.path.exists(f'V/verify{n}.txt'):
        for l in open(f'V/verify{n}.txt'):
            m=re.match(r'\s*-?\s*([BF]\d+)\s*:\s*(CONFIRMED MATTERS|CONFIRMED MINOR|REFUTED|UNSURE)',l.strip())
            if m: v[m.group(1)]=m.group(2)
    keep=[];demoted=[];dropped=[]
    for s,k,t in a:
        lab=f'{s}{k}'; st=v.get(lab)
        if s in 'BF' and st=='REFUTED': dropped.append((lab,t)); continue
        if s in 'BF' and st=='CONFIRMED MINOR' and 'Breaks rule' not in t:
            ns={'B':'F','F':'N'}[s]
            if ns=='N': demoted.append(t); continue
            keep.append(('F',t)); continue
        keep.append((s,t))
    nits=[t for s,t in keep if s=='N']+demoted
    out=[(s,t) for s,t in keep if s!='N']+[('N',t) for t in nits]
    return out,dropped,v

def build(ns, tag, seed=7):
    rnd=random.Random(seed); key={}; doc=[]
    for n in ns:
        p=P[n]
        A=[t for s,t in final_audit(n)[0]]
        B=[t for _,t in parse_list(open(f'B/report{n}.md').read())]
        C=[t for _,t in parse_list(open(f'C/report{n}.md').read())]
        D=[c['text'] for c in CAND[p['url']].get('claude-code',[])]
        arms=[('A',A),('B',B),('C',C),('D',D)]; rnd.shuffle(arms)
        labs=['W','X','Y','Z']; key[n]={l:a for l,(a,_) in zip(labs,arms)}
        doc.append({'pr':n,'title':p['title'],'golden':[{'id':f'g{n}_{i}','comment':g['comment']} for i,g in enumerate(p['golden'])],
                    'lists':{l:[{'id':f'{l}{i+1}','text':t} for i,t in enumerate(c)] for l,(_,c) in zip(labs,arms)}})
    json.dump(doc,open(f'J/input_{tag}.json','w'),indent=1)
    json.dump(key,open(f'<bench>/key_{tag}.json','w'),indent=1)
    return doc
if __name__=='__main__':
    ns=[int(x) for x in sys.argv[2].split(',')]; d=build(ns,sys.argv[1])
    for x in d: print(x['pr'], {l:len(v) for l,v in x['lists'].items()}, len(x['golden']))
