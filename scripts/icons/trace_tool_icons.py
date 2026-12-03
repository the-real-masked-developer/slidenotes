"""Relève les formes des icônes d'outils (surligneur, stylo bille, plume, pinceau) sur les modèles
de docs/design/icones/*.jpg et écrit shapes.json (coordonnées 0..1). Sidenotes/Views/ToolIcons.swift
est généré à partir de ce fichier. Usage : cd docs/design/icones && python3 ../../../scripts/icons/trace_tool_icons.py
"""
import numpy as np, colorsys, json, sys
from PIL import Image
from collections import deque

def classify(a):
    f=a/255.0
    mx=f.max(-1); mn=f.min(-1); v=mx; s=np.where(mx>0,(mx-mn)/np.maximum(mx,1e-6),0)
    lab=np.zeros(a.shape[:2],np.int8)              # 0 fond
    lab[(v<0.42)]=1                                 # contour noir
    lab[(s>0.52)&(v>0.55)]=2                        # couleur principale
    lab[(s>0.14)&(s<=0.52)&(v>0.78)]=3              # couleur pâle
    lab[(s<=0.14)&(v>0.80)&(v<=0.955)]=4            # clair (blanc cassé)
    lab[(s<=0.2)&(v>=0.42)&(v<=0.80)]=5             # gris
    return lab

def components(mask):
    h,w=mask.shape; seen=np.zeros_like(mask,bool); comps=[]
    ys,xs=np.nonzero(mask)
    for y0,x0 in zip(ys,xs):
        if seen[y0,x0]: continue
        q=deque([(y0,x0)]); seen[y0,x0]=True; pts=[]
        while q:
            y,x=q.popleft(); pts.append((y,x))
            for dy,dx in ((1,0),(-1,0),(0,1),(0,-1)):
                yy,xx=y+dy,x+dx
                if 0<=yy<h and 0<=xx<w and mask[yy,xx] and not seen[yy,xx]:
                    seen[yy,xx]=True; q.append((yy,xx))
        comps.append(pts)
    return comps

def trace(pts, shape):
    h,w=shape
    m=np.zeros((h+2,w+2),bool)
    for y,x in pts: m[y+1,x+1]=True
    # départ : pixel le plus haut puis le plus à gauche
    ys,xs=np.nonzero(m); i=np.lexsort((xs,ys))[0]; start=(ys[i],xs[i])
    dirs=[(-1,0),(-1,1),(0,1),(1,1),(1,0),(1,-1),(0,-1),(-1,-1)]
    cur=start; back=6   # on arrive par la gauche
    out=[cur]
    for _ in range(200000):
        found=False
        for k in range(8):
            d=(back+1+k)%8
            ny,nx=cur[0]+dirs[d][0],cur[1]+dirs[d][1]
            if m[ny,nx]:
                back=(d+4)%8; cur=(ny,nx); found=True; break
        if not found: break
        if cur==start: break
        out.append(cur)
    return [(x-1,y-1) for y,x in out]

def dp(points, eps):
    if len(points)<3: return points
    a=np.array(points,float)
    def rec(i,j):
        if j<=i+1: return [i]
        p,q=a[i],a[j]; d=q-p; L=np.hypot(*d)
        seg=a[i+1:j]
        if L==0: dist=np.hypot(*(seg-p).T)
        else: dist=np.abs(d[0]*(seg[:,1]-p[1])-d[1]*(seg[:,0]-p[0]))/L
        k=int(np.argmax(dist))
        if dist[k]>eps: return rec(i,i+1+k)+rec(i+1+k,j)
        return [i]
    # fermé : couper au point le plus éloigné du départ
    far=int(np.argmax(np.hypot(*(a-a[0]).T)))
    idx=rec(0,far)+rec(far,len(a)-1)+[len(a)-1]
    res=[points[i] for i in sorted(set(idx))]
    return res

def run(name, down=2, eps=1.1, minarea=40):
    img=Image.open(name+'.jpg').convert('RGB')
    w,h=img.size
    img=img.resize((w//down,h//down),Image.BOX)
    a=np.asarray(img).astype(float)
    lab=classify(a)
    # nettoyage (bruit JPEG) : ouverture puis fermeture de chaque classe
    def shift_and(m,op):
        r=m.copy()
        for dy in (-1,0,1):
            for dx in (-1,0,1):
                sh=np.roll(np.roll(m,dy,0),dx,1)
                r = (r & sh) if op=='and' else (r | sh)
        return r
    clean=np.zeros_like(lab)
    for code in (1,2,3,4,5):
        m=lab==code
        m=shift_and(shift_and(m,'and'),'or')      # ouverture
        if code in (3,4):                          # zones claires : ouverture plus forte (bord antialiasé)
            m=shift_and(shift_and(shift_and(shift_and(m,'and'),'and'),'or'),'or')
        m=shift_and(shift_and(m,'or'),'and')      # fermeture
        clean[m & (clean==0)]=code
    lab=clean
    fg=lab>0
    comps=components(fg)
    comps.sort(key=len,reverse=True)
    sil=comps[0]
    silmask=np.zeros(lab.shape,bool)
    for y,x in sil: silmask[y,x]=True
    # trait souligné : plus grand composant coloré hors silhouette
    under=None
    for c in comps[1:]:
        if len(c)<200: continue
        vals=[lab[y,x] for y,x in c[:400]]
        if sum(v in (2,3) for v in vals)>len(vals)*0.6: under=c; break
    def with_holes(c):
        m=np.zeros(lab.shape,bool)
        for y,x in c: m[y,x]=True
        ys,xs=np.nonzero(m); y0,y1,x0,x1=ys.min(),ys.max(),xs.min(),xs.max()
        sub=~m[y0:y1+1,x0:x1+1]
        holes=[]
        for hc in components(sub):
            if len(hc)<minarea//2: continue
            if any(y==0 or x==0 or y==y1-y0 or x==x1-x0 for y,x in hc): continue
            holes.append(trace([(y+y0,x+x0) for y,x in hc],lab.shape))
        return [trace(c,lab.shape)]+holes
    shapes=[('outline',[trace(sil,lab.shape)])]
    for role,code in (('main',2),('pale',3),('light',4),('gray',5)):
        mk=(lab==code)&silmask
        for c in components(mk):
            if len(c)>=minarea: shapes.append((role,with_holes(c)))
    if under:
        um=np.zeros(lab.shape,bool)
        core=[(y,x) for y,x in under if lab[y,x]==2]
        cs=components(np.isin(np.arange(lab.size).reshape(lab.shape), []) ) if False else None
        mk=np.zeros(lab.shape,bool)
        for y,x in core: mk[y,x]=True
        cc=sorted(components(mk),key=len,reverse=True)
        if cc: shapes.append(('mark',[trace(cc[0],lab.shape)]))
    # boîte carrée commune
    allpts=[p for r,ss in shapes for s in ss for p in s]
    xs=[p[0] for p in allpts]; ys=[p[1] for p in allpts]
    x0,x1,y0,y1=min(xs),max(xs),min(ys),max(ys)
    side=max(x1-x0,y1-y0)*1.04
    cx,cy=(x0+x1)/2,(y0+y1)/2
    res=[]
    for role,ss in shapes:
        e=eps*1.8 if role in ('light','outline') else eps
        res.append((role,[[((x-cx)/side+0.5,(y-cy)/side+0.5) for x,y in dp(s,e)] for s in ss]))
    return res

out={}
for n in ['hl','ball','fountain','brush']:
    r=run(n)
    out[n]=r
    print(n,[(role,[len(p) for p in ps]) for role,ps in r])
json.dump(out,open('shapes.json','w'))
