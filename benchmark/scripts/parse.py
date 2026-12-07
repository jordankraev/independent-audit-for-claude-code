import re,sys
def parse_audit(text):
    """numbered findings per section of an auditor report: [(sec, num, text)]"""
    out=[];sec=None;cur=None
    for line in text.splitlines():
        s=line.strip()
        if re.match(r'^(BLOCKERS?)\b',s): sec='B';continue
        if re.match(r'^FIX\b',s) and not s.startswith('FIXED'): sec='F';continue
        if re.match(r'^NITS?\b',s): sec='N';continue
        if re.match(r'^(FIXED|QUESTIONS|NOT COVERED|LIMITS|VERDICT|GOAL MET|Minor, left out|Dropped after)',s): sec=None;cur=None;continue
        m=re.match(r'^(\d+)\.\s+(.*)',s)
        if sec and m: cur=[sec,int(m.group(1)),m.group(2)]; out.append(cur); continue
        if cur and s and sec: cur[2]+=' '+s
    return out
def parse_list(text):
    out=[];cur=None
    for line in text.splitlines():
        s=line.strip(); m=re.match(r'^(\d+)[.)]\s+(.*)',s)
        if m: cur=[int(m.group(1)),m.group(2)]; out.append(cur)
        elif cur and s and not s.startswith('#'): cur[1]+=' '+s
    return out
