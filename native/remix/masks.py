from pathlib import Path
import numpy as np
from struct import unpack_from
import sys
addon=Path(sys.argv[1])
root=addon/'materials/ghm_physblood'
def alpha(path):
 data=path.read_bytes()
 w,h=unpack_from('<HH',data,16)
 assert unpack_from('<I',data,52)[0]==15
 b=np.frombuffer(data[-w*h:],dtype='<u8')[::2]
 lo=(b&255).astype('i4')
 hi=(b>>8&255).astype('i4')
 t=[lo,hi]
 for i in range(2,8):
  t.append(np.where(lo>hi,((8-i)*lo+(i-1)*hi+3)//7,((6-i)*lo+(i-1)*hi+2)//5 if i<6 else (255 if i==7 else 0)))
 table=np.stack(t,axis=1).astype('u1')
 p=np.stack([table[np.arange(len(b)),(b>>(16+3*i))&7] for i in range(16)],axis=1)
 return p.reshape(h//4,w//4,4,4).transpose(0,2,1,3).reshape(h,w)
a=alpha(root/'remix/stains.vtf')
blocks=[a[(k//4)*256:(k//4+1)*256,(k%4)*256:(k%4+1)*256] for k in range(16)]
blocks.extend(alpha(root/f'crb/bp{k}.vtf') for k in range(1,37))
out=addon/'data_static/ghmpb/remix/walls.dat'
out.parent.mkdir(parents=True,exist_ok=True)
assert len(blocks)==52
with out.open('wb') as f:
 for g in blocks:
  l=g.shape[0]//128
  assert g.shape==(128*l,128*l)
  c=g.reshape(128,l,128,l).mean(axis=(1,3)).round().astype('u1')
  f.write(c.tobytes())
