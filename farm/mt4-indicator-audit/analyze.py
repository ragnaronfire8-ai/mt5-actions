import csv, json, os, sys, math
from collections import defaultdict
EMPTY=2147483647.0
def val(x):
    try:
        v=float(x)
    except:
        return None
    if abs(v)>=EMPTY-1 or v==0.0:
        return None
    return v
def analyze(path):
    rows=[]
    with open(path,newline='',encoding='utf-8',errors='ignore') as f:
        for r in csv.DictReader(f):
            rows.append(r)
    if not rows:
        return {'file':os.path.basename(path),'rows':0,'error':'empty'}
    bcols=[c for c in rows[0].keys() if c and c[0]=='b' and c[1:].isdigit()]
    final={}
    bars=[]
    for r in rows:
        if r.get('event')=='FINAL':
            t=int(float(r['bar']))
            final[t]=r
            bars.append(t)
    bars=sorted(set(bars))
    idx={t:i for i,t in enumerate(bars)}
    sparse=[]
    for b in bcols:
        nz=sum(1 for t in bars if val(final[t].get(b)) is not None)
        frac=(nz/len(bars)) if bars else 0
        if 0<nz and frac<=0.35:
            sparse.append(b)
    if not sparse:
        sparse=bcols[:]
    seen={}
    closev={}
    for r in rows:
        ev=r.get('event')
        if ev not in ('FIRST','CHANGE','CLOSE1','CLOSE2'):
            continue
        t=int(float(r['bar']))
        for b in sparse:
            v=val(r.get(b))
            if v is None:
                continue
            if ev in ('FIRST','CHANGE') and (t,b) not in seen:
                seen[(t,b)]=(v,ev,int(float(r['tick'])))
            if ev=='CLOSE1':
                closev[(t,b)]=v
    per={}
    signals=[]
    for b in sparse:
        live=[t for (t,bb) in seen if bb==b]
        fin=[t for t in bars if val(final[t].get(b)) is not None]
        disappeared=[t for t in live if t in final and val(final[t].get(b)) is None]
        appeared_final=[t for t in fin if (t,b) not in seen and (t,b) not in closev]
        moved=[]
        for t in live:
            if t in final:
                fv=val(final[t].get(b))
                if fv is not None and abs(fv-seen[(t,b)][0])>max(1e-8,abs(fv)*1e-6):
                    moved.append(t)
        per[b]={'live_seen':len(live),'final_nonempty':len(fin),'disappeared':len(disappeared),'appeared_only_final':len(appeared_final),'moved_value':len(moved),'disappeared_bars':disappeared[:20]}
        for t in sorted(set(live)|set(fin)):
            if t not in idx or idx[t]+1>=len(bars):
                continue
            src='live' if (t,b) in seen else 'final'
            v=seen[(t,b)][0] if (t,b) in seen else val(final[t].get(b))
            if v is None:
                continue
            r=final[t]; o,h,l,c=[float(r[k]) for k in ('o','h','l','c')]
            direction=None
            if v<l: direction='buy'
            elif v>h: direction='sell'
            signals.append({'bar':t,'buffer':b,'value':v,'source':src,'direction':direction,'close':c,'i':idx[t]})
    dedup={}
    for s in signals:
        if s['direction']:
            dedup.setdefault((s['bar'],s['direction']),s)
    sig=sorted(dedup.values(),key=lambda x:x['bar'])
    def win(s,offset):
        j=s['i']+offset
        if j>=len(bars): return None
        nc=float(final[bars[j]]['c'])
        if nc==s['close']: return False
        return (nc>s['close']) if s['direction']=='buy' else (nc<s['close'])
    g0=[win(s,1) for s in sig]; g0=[x for x in g0 if x is not None]
    g1=[];g2=[];seq=[]
    for s in sig:
        w0=win(s,1)
        if w0 is None: continue
        if w0:
            seq.append(0); continue
        w1=win(s,2)
        if w1 is None: continue
        g1.append(w1)
        if w1:
            seq.append(1); continue
        w2=win(s,3)
        if w2 is None: continue
        g2.append(w2); seq.append(2 if w2 else 3)
    maxloss=0;cur=0
    for x in seq:
        if x==3:
            cur+=1; maxloss=max(maxloss,cur)
        else:
            cur=0
    def rate(a):
        return {'n':len(a),'wins':sum(1 for x in a if x),'winrate_pct':round(100*sum(1 for x in a if x)/len(a),2) if a else None}
    return {'file':os.path.basename(path),'rows':len(rows),'final_bars':len(bars),'sparse_buffers':sparse,'per_buffer':per,'signals_direction_known':len(sig),'next_candle':rate(g0),'gale1_after_loss':rate(g1),'gale2_after_gale1_loss':rate(g2),'recovery_step_counts':{str(k):seq.count(k) for k in range(4)},'max_consecutive_full_gale_losses':maxloss,'simulated_lot_progression':[0.01,0.02,0.04],'note':'direction inferred from arrow position vs bar high/low; lot progression is simulation only, indicator placed no orders'}
def main():
    if len(sys.argv)>=3 and sys.argv[1]=='aggregate':
        root=sys.argv[2]; out=[]
        for dp,dn,fn in os.walk(root):
            for n in sorted(fn):
                if n.endswith('.summary.json'):
                    try:
                        out.append(json.load(open(os.path.join(dp,n),encoding='utf-8')))
                    except Exception as e:
                        out.append({'file':n,'error':str(e)})
        print(json.dumps(out,indent=2))
        return
    path=sys.argv[1]
    res=analyze(path)
    print(json.dumps(res,indent=2))
    with open(path+'.summary.json','w',encoding='utf-8') as f:
        json.dump(res,f,indent=2)
if __name__=='__main__':
    main()
