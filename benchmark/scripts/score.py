import json,collections,sys
P={p['n']:p for p in json.load(open('<bench>/prs.json'))}
names={'A':'/audit v1.6','B':'Plain Claude review','C':'Claude self-review','D':'Claude Code (published)'}
rows=[]  # per pr per arm
for t in ['j1','j2','j3','j4','j5','j6']:
    key=json.load(open(f'<bench>/key_{t}.json')); out=json.load(open(f'J/output_{t}.json')); inp={x['pr']:x for x in json.load(open(f'J/input_{t}.json'))}
    for o in out:
        n=o['pr']
        for lab,r in o['lists'].items():
            arm=key[str(n)][lab]; m={x['golden'] for x in r['matches']}
            rows.append({'pr':n,'arm':arm,'matched':sorted(m),'findings':len(inp[n]['lists'][lab]),'mf':len(set(r['matched_findings']))})
json.dump(rows,open('results_rows.json','w'),indent=1)
def agg(filt=lambda p:True, sev=None):
    T=collections.defaultdict(lambda:[0,0,0,0])
    for r in rows:
        p=P[r['pr']]
        if not filt(p): continue
        for i,g in enumerate(p['golden']):
            s='Low' if g['severity']=='Low' else 'Medium+'
            if sev and s!=sev: continue
            T[r['arm']][1]+=1; T[r['arm']][0]+= f"g{r['pr']}_{i}" in r['matched']
        if not sev: T[r['arm']][2]+=r['mf']; T[r['arm']][3]+=r['findings']
    return T
for label,f in [('ALL 30',lambda p:True),('NEVER USED 15',lambda p:p['seen']=='untouched')]:
    print('==',label)
    T=agg(f); M=agg(f,'Medium+'); L=agg(f,'Low')
    for a in 'ABCD':
        g,G,mf,F=T[a]
        print(f"{names[a]:26} all {g}/{G} {g/G:.0%} | medium+ {M[a][0]}/{M[a][1]} {M[a][0]/M[a][1]:.0%} | low {L[a][0]}/{L[a][1]} | findings {F} hit-rate {mf/F:.0%}")
# per repo
print('== by project (all 30)')
for repo in sorted({p['repo'].split('-')[0] for p in P.values()}):
    T=agg(lambda p:p['repo'].split('-')[0]==repo)
    print(repo, ' '.join(f"{a}:{T[a][0]}/{T[a][1]}" for a in 'ABCD'))
# head to head per PR
w=collections.Counter()
for n in P:
    c={r['arm']:len(r['matched']) for r in rows if r['pr']==n}
    for o in 'BCD':
        w[(o,'win' if c['A']>c[o] else 'tie' if c['A']==c[o] else 'loss')]+=1
print(dict(w))
