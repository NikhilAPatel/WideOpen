import numpy as np
from scipy.optimize import least_squares
def sstep(x,a,b):
    t=np.clip((x-a)/(b-a),0,1); return t*t*(3-2*t)
def make(S,w,tail):
    R=S*np.sqrt(2); r=np.linspace(0,R,800); dr=r[1]-r[0]
    # fraction of circle of radius r that lies inside the square support
    frac=np.ones_like(r); m=r>S; frac[m]=np.clip(1-(4/np.pi)*np.arccos(np.clip(S/r[m],-1,1)),0.02,1)
    W=np.sqrt((r+0.03)*dr)*np.where(r>1+w,tail,1.0)*np.sqrt(frac)
    return r,W,1-sstep(r,1-w,1+w)
def basis(p,r):
    a,b=p[:5],p[5:]; return np.stack(sum([[np.exp(-b[j]*r*r)*np.cos(a[j]*r*r),np.exp(-b[j]*r*r)*np.sin(a[j]*r*r)] for j in range(5)],[]),1)
def solve(p,r,W,T,lam=2e-4):
    A=np.vstack([basis(p,r)*W[:,None],lam*np.eye(10)]); return np.linalg.lstsq(A,np.concatenate([T*W,np.zeros(10)]),rcond=None)[0]
