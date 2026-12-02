# App icon: one point of light through the five-component kernel, five times over.
import json, numpy as np
from PIL import Image
k=json.load(open('Engine/kernel-fit.json')); N=1024
yy,xx=np.mgrid[0:N,0:N].astype(float)
def prof(name,cx,cy,R):
    r2=((xx-cx)**2+(yy-cy)**2)/R**2
    f=sum(np.exp(-b*r2)*(A*np.cos(a*r2)+B*np.sin(a*r2)) for a,b,(A,B) in zip(k['a'],k['b'],k['profiles'][name]))
    return np.where(r2<1.44,np.clip(f,0,None),0)
g=np.zeros((N,N,3))+np.array([0.010,0.012,0.018])+0.02*(1-yy/N)[...,None]*np.array([0.5,0.7,1.2])
cx,cy=512,512
for i,(c,e) in enumerate([((1.0,.46,.10),.42),((1.0,.62,.22),.40),((1.0,.78,.48),.36),((.62,.74,1.0),.30),((1.0,.36,.12),.40)]):
    t=-np.pi/2+i*2*np.pi/5
    g+=prof('bubble',cx+185*np.cos(t),cy+185*np.sin(t),250)[...,None]*np.array(c)*e
g+=prof('disc',cx,cy,44)[...,None]*np.array([1,.97,.9])*1.6
v=1-np.exp(-g*1.5)
s=np.where(v<=.0031308,12.92*v,1.055*np.clip(v,0,None)**(1/2.4)-.055)
im=Image.fromarray((np.clip(s,0,1)*255+np.random.default_rng(0).random(s.shape)).clip(0,255).astype('uint8'))
import os
d='App/Assets.xcassets/AppIcon.appiconset'; os.makedirs(d,exist_ok=True); im.save(d+'/icon.png')
json.dump({"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}},open(d+'/Contents.json','w'))
