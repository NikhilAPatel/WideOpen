import numpy as np, json
from scipy.optimize import least_squares
from fit2lib import sstep, make, basis
S,w,tail=1.2,0.10,5
r,W,D=make(S,w,tail)
def norm(T):  # equal energy to unit disc
    e=np.trapezoid(T*r,r); return T*(np.trapezoid(D*r,r)/e)
# soft-rim bubble: rise to the rim then falls with the disc edge
profiles={
 'disc': D,
 'bubble': norm(D*(0.62+0.95*np.clip(r,0,1.1)**4)),
 'creamy': norm(np.exp(-2.2*r*r)*(1-sstep(r,0.75,1.25))),
 'donut': norm(D*sstep(r,0.30,0.58)),
}
names=list(profiles); wt={'disc':1.6,'bubble':1.0,'creamy':1.0,'donut':.45}
lam=4e-4
def solve(p,T):
    A=np.vstack([basis(p,r)*W[:,None],lam*np.eye(10)]); return np.linalg.lstsq(A,np.concatenate([T*W,np.zeros(10)]),rcond=None)[0]
def res(p):
    Bm=basis(p,r); o=[]
    for k in names:
        c=solve(p,profiles[k]); o+= [wt[k]*(Bm@c-profiles[k])*W, wt[k]*lam*c]
    return np.concatenate(o)
rng=np.random.default_rng(2); best=None
for s in [np.array([1.686,4.998,8.244,11.901,16.116,4.893,4.712,4.053,2.929,1.513])]+[np.concatenate([np.sort(rng.uniform(.3,20,5)),rng.uniform(.8,6,5)]) for _ in range(14)]:
    try:o=least_squares(res,s,bounds=([0]*5+[0.5]*5,[40]*5+[12]*5),max_nfev=150)
    except Exception: continue
    if best is None or o.cost<best.cost: best=o
p=best.x; o=np.argsort(p[:5]); p=np.concatenate([p[:5][o],p[5:][o]])
out={'support':S,'a':p[:5].tolist(),'b':p[5:].tolist(),'profiles':{}}
Bm=basis(p,r)
for k in names:
    c=solve(p,profiles[k]); f=Bm@c
    # energy normalise
    s=np.trapezoid(D*r,r)/np.trapezoid(f*r*np.ones_like(r),r); c=c*s; f=f*s
    ins=(r<.84); outm=r>1.16
    print(k,'err_in',abs(f-profiles[k])[ins].max().round(4),'leak',abs(f[outm]).max().round(4),'max|c|',abs(c).max().round(2))
    out['profiles'][k]=[[float(c[2*j]),float(c[2*j+1])] for j in range(5)]
print(np.round(p,4))
json.dump(out,open('kernel.json','w'),indent=1)
# 2D float16 simulation on a point light: exact-disc vs CSC
def csc_point(R,prof,dt,hdr=20.0):
    n=int(np.ceil(R*S)); x=np.arange(-n,n+1)/R
    img=np.zeros((4*n+1,4*n+1),dtype=np.float32); c0=2*n; img[c0,c0]=hdr
    acc=np.zeros_like(img)
    for j in range(5):
        k=np.exp(-p[5+j]*x*x)*np.exp(1j*p[j]*x*x)
        h=np.zeros(img.shape,complex)
        for i,t in enumerate(range(-n,n+1)): h+=np.roll(img,t,1)*k[i]
        h=(h.real.astype(dt)+1j*h.imag.astype(dt))
        v=np.zeros(img.shape,complex)
        for i,t in enumerate(range(-n,n+1)): v+=np.roll(h,t,0)*k[i]
        A,B=out['profiles'][prof][j]; acc+= (A*v.real+B*v.imag).astype(np.float32)   # cos->A, sin->B
    return acc
for R in (8,16,30):
    a32=csc_point(R,'disc',np.float32); a16=csc_point(R,'disc',np.float16)
    s=a32.sum()/20
    yy,xx=np.mgrid[:a32.shape[0],:a32.shape[1]]; c0=a32.shape[0]//2; d=np.hypot(yy-c0,xx-c0)/R
    ref=np.interp(d,r,D,right=0)
    e=(a32/20/s-ref/ref.sum())*ref.sum()
    print('R',R,'2D max err (disc level=1): interior',abs(e[d<.84]).max().round(4),'outside',abs(e[d>1.16]).max().round(4),'| float16 drift',abs(a16-a32).max()/20)
