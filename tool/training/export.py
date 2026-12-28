import torch,struct,sys,numpy as np
from net import Net
for t,c in(('stars',12),('denoise',13)):
    sl=.1 if c==12 else 0.; n=Net(c,slope=sl); n.load_state_dict(torch.load(t+'.pt')); b=b'ANN1'+struct.pack('<2H',len(n.l),int(sl*1000))
    for l in n.l: b+=struct.pack('<3H',l.kernel_size[0],l.in_channels,l.out_channels)+l.weight.detach().numpy().astype('<f2').tobytes()+l.bias.detach().numpy().astype('<f2').tobytes()
    open('../../assets/models/'+t+'.bin','wb').write(b); print(t,len(b))
