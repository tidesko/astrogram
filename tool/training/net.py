import torch,torch.nn as nn,torch.nn.functional as F
class Net(nn.Module):
    def __init__(s,cin=12,w=(24,40,64,80),slope=0.):
        super().__init__(); C=lambda a,b:nn.Conv2d(a,b,3,padding=1); D=lambda a,b:nn.Conv2d(a,b,2,stride=2); a,b,c,d=w; s.slope=slope
        # order here is the order of the weight file
        s.l=nn.ModuleList([C(cin,a),C(a,a),D(a,b),C(b,b),C(b,b),D(b,c),C(c,c),C(c,c),D(c,d),C(d,d),C(d,d),
            nn.Conv2d(d,c,1),C(c,c),C(c,c),nn.Conv2d(c,b,1),C(b,b),C(b,b),nn.Conv2d(b,a,1),C(a,a),C(a,12)])
    def forward(s,x,cond=None):
        l=s.l; r=lambda t:F.leaky_relu(t,s.slope); u=lambda t:F.interpolate(t,scale_factor=2,mode='nearest')
        z=F.pixel_unshuffle(x,2); i=z if cond is None else torch.cat([z,cond],1)
        e0=r(l[1](r(l[0](i)))); e1=r(l[2](e0)); e1=e1+r(l[4](r(l[3](e1)))); e2=r(l[5](e1)); e2=e2+r(l[7](r(l[6](e2))))
        t=r(l[8](e2)); t=t+r(l[10](r(l[9](t))))
        t=u(l[11](t))+e2; t=t+r(l[13](r(l[12](t)))); t=u(l[14](t))+e1; t=t+r(l[16](r(l[15](t))))
        t=u(l[17](t))+e0; t=r(l[18](t)); return x+F.pixel_shuffle(l[19](t),2)
