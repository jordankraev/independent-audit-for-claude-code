import sys,json,os; sys.path.insert(0,'<bench>/run')
from parse import parse_audit
P={p['n']:p for p in json.load(open('<bench>/prs.json'))}
need=[]
for n,p in sorted(P.items()):
    f=f'A/report{n}.md'
    if not os.path.exists(f) or os.path.exists(f'V/prompt{n}.txt'): continue
    a=parse_audit(open(f).read())
    items=[(f"{s}{k}",t) for s,k,t in a if s in 'BF']
    if not items or not (any(s=='B' for s,_,_ in a) or p['model']=='opus'):
        open(f'V/none{n}','w').write('no double-check needed\n'); continue
    open(f'V/brief{n}.txt','w').write(f"MODE: VERIFY\nPROJECT: {p['dir']} (git repo checked out at SNAPSHOT)\nBASE: {p['base']}\nSNAPSHOT: {p['head']}\nFINDINGS:\n"+"\n".join(f"{l}. {t}" for l,t in items)+"\n")
    open(f'V/prompt{n}.txt','w').write(f"Read <repo>/src/auditor.md and follow it exactly as your instructions; you are in its VERIFY mode. Your brief is in <bench>/run/V/brief{n}.txt (read all of it). Work only inside {p['dir']}: no web or search tools, don't read anything else under <home> or elsewhere on disk, don't edit any files there. When done, save your VERIFY output (exactly the format auditor.md gives) with the Bash tool using a quoted heredoc: cat > <bench>/run/V/verify{n}.txt <<'REPORT_END' ... REPORT_END. That is the only file you may write. Final message: just the counts of CONFIRMED MATTERS, CONFIRMED MINOR, REFUTED and UNSURE.")
    need.append((n,p['model'],len(items)))
print(need)
