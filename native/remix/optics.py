import struct, numpy as np
from pathlib import Path
w,h=256,1024
path=Path(__file__).parent / "materials"
header=struct.pack('<4s31I',b'DDS ',124,0x2100f,h,w,w*4,0,11,*[0]*11,32,0x41,0,32,0xff0000,0xff00,0xff,0xff000000,0x401008,0,0,0,0)
def save(name,channels):
    pixels=np.empty((h,w,4),np.uint8)
    pixels[:,:,:3]=np.rint(np.clip(channels[:,:,::-1],0,1)*255)
    pixels[:,:,3]=255
    data=bytearray(header)
    for i in range(11):
        data.extend(pixels.tobytes())
        if i==10:break
        H,W=pixels.shape[:2]
        pixels=np.rint(pixels.reshape(H//2,2,max(W//2,1),min(W,2),4).mean(axis=(1,3))).astype(np.uint8)
    (path/(name+".dds")).write_bytes(data)
def smooth(x):
    v=x.clip(0,1)
    return v*v*(3-2*v)
def km(mu,S,d,R):
    a=1+2*mu/S
    b=np.sqrt(a*a-1)
    t=np.tanh(np.minimum(b*S*d,20))
    return (t-R*(a*t-b))/(a*t-R*t+b)
y=np.arange(h)[:,None,None]
bt=np.clip(y//64-7,0,7)
oxy=np.minimum(y//64,7)/7
wet=np.clip((y%64-12)/39,0,1)
depth=4*np.linspace(0,1,w)[None,:,None]**2
wd=depth*wet
dd=depth-wd
mw=np.array([[15.8,2.65,140,240],[.5,.42,.6,20],[5,8,1,9],[10,3.5,7,22],[.9,.75,.42,.3],[25.8,18.8,21,52.3],[12,8,2.2,.28],[3.5,.32,14,.45]])[bt[...,0]]
mw[:512]+=(np.array([4.9,.145,110,156])-mw[:512])*oxy[:512]
md=np.array([[10,2.6,42.25,18.125],[2,2.5,5,18],[8,9,4,12],[16,7,14,22],[1.6,1.4,.9,.7],[26,19,21,52],[14,10,3.5,.9],[5,.9,16,1.4]])[bt[...,0]]
sd=np.where(bt==0,[.75,.8,.7,.6],[1.,1.,1.2,1.4])
sw=.75*np.array([1.54,1.54,1.14,1.72])
base=km(md,sd,dd,.24)
r=km(mw,sw,wd,base)
r*=.55+.45*np.exp(-np.array([.96,3.6,8.7,11.4])*2*np.maximum(wd-.52,0))
r+=(.94*.52*r/(1-.48*r)-r)*smooth((wd-.004)/.036)
rgb=r@np.array([[.35,.1,0],[.65,0,0],[0,.9,.12],[0,0,.88]])
fresh=smooth(wet/.48)
red=np.array([.56,.60,.29])+fresh*np.array([2.09,.25,1.01])
rgb=np.where(bt==0,rgb*red,rgb)
save('pool_km',np.where(rgb<.0031308,12.92*rgb,1.055*rgb**(1/2.4)-.055))
rough=.81+.16*(1-fresh)-(.12+.053*smooth(wd/.62))*smooth(wet*1.35)
save('pool_km_rough',rough)
print("optical LUT",w,h,"red reflectance",rgb[435,[40,95,180],0])
