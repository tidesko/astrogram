import sys,time,math,io,numpy as np,torch,torch.nn.functional as F
from PIL import Image
from net import Net
task,mins=sys.argv[1],float(sys.argv[2]); torch.set_num_threads(1); torch.manual_seed(1); r=np.random.default_rng(5)
D=np.load('data.npy',mmap_mode='r'); nv=320; ntr=len(D)-nv
B3=torch.tensor([1,4,6,4,1.])/16; K=(B3[:,None]*B3)[None,None].repeat(3,1,1,1)
def d0(n): return n-F.conv2d(F.pad(n,(2,2,2,2),mode='reflect'),K,groups=3)
def batch(idx,r,noiseless=False):
    a=torch.from_numpy(D[np.sort(idx)].astype('f4')/65535); 
    k=r.integers(4); a=torch.rot90(a,int(k),(3,4)); a=a.flip(4) if r.random()<.5 else a
    if r.random()<.5: a=a[:,:,[0,2,1]]
    S,B=a[:,0],a[:,1]; n=len(S)
    top=.09 if task=='denoise' else .03
    s=torch.from_numpy((top*r.random(n)**1.6).astype('f4'))[:,None,None,None]
    if task=='stars': s=s*(torch.from_numpy(r.random(n).astype('f4'))[:,None,None,None]>.3)
    ch=torch.from_numpy(r.uniform(.6,1.4,(n,3,1,1)).astype('f4')); e=torch.randn_like(S)
    if r.random()<.75:                                   # blotchy noise from debayering, stacking, resizing
        b=r.uniform(.35,1.1); g=torch.exp(-torch.arange(-3,4.)**2/(2*b*b)); g=g/g.sum(); G=(g[:,None]*g)[None,None].repeat(3,1,1,1)
        e=F.conv2d(F.pad(e,(3,3,3,3),mode='reflect'),G,groups=3)/float((G[0,0]**2).sum().sqrt())
    if r.random()<.3: e=.7*e+.7*e.mean(1,keepdim=True)*1.7
    I=(S+e*s*ch*(1.25-S)**r.uniform(0,2)).clamp(0,1)
    if r.random()<.5:
        q=int(r.integers(78,98)); I=torch.stack([torch.from_numpy(np.asarray(Image.open(io.BytesIO((lambda f:(Image.fromarray((x.permute(1,2,0).numpy()*255+.5).astype('u1')).save(f,'JPEG',quality=q),f.getvalue())[1])(io.BytesIO())))).astype('f4')/255).permute(2,0,1) for x in I])
    if task=='stars': return I,B,None
    c=d0(I-S).std((1,2,3),keepdim=True)*torch.from_numpy(r.uniform(.8,1.25,(n,1,1,1)).astype('f4'))*20
    return I,S,c.expand(-1,1,64,64)
MK=lambda:Net(12,slope=.1) if task=='stars' else Net(13)
net=MK()
if task=='stars':
    torch.nn.init.zeros_(net.l[19].weight); torch.nn.init.zeros_(net.l[19].bias)
    amt=np.array([np.abs(D[i,0,1,::2,::2].astype('f4')-D[i,1,1,::2,::2]).mean()/65535 for i in range(len(D))]); rich=np.flatnonzero(amt[:ntr]>np.quantile(amt[:ntr],.35)); print('rich',len(rich),np.quantile(amt,[.1,.35,.5,.9]))
net=net.to(memory_format=torch.channels_last); print(sum(p.numel() for p in net.parameters()))
ema={k:v.clone() for k,v in net.state_dict().items()}
opt=torch.optim.AdamW(net.parameters(),(1.5e-3 if task=='stars' else 2e-3),weight_decay=1e-4); t0=time.time(); it=0; tl=0
gx=lambda x:x[...,1:]-x[...,:-1]; gy=lambda x:x[...,1:,:]-x[...,:-1,:]
ch=lambda d:(d*d+1e-6).sqrt().mean()
vr=np.random.default_rng(9); V=[batch(ntr+np.arange(i,i+32),vr) for i in range(0,nv,32)]
def val():
    m=MK(); m.load_state_dict(ema)
    if task=='stars':
        with torch.no_grad():
            a=b=z=0.
            for I,T,c in V: M=((I-T).abs().amax(1,keepdim=True)>.04).float(); a+=((m(I)-T).abs()*M).sum().item(); b+=((I-T).abs()*M).sum().item(); z+=((m(I)-T).abs()*(1-M)).mean().item()/len(V)
        return a/b,z*1000
    with torch.no_grad(): return np.mean([(-10*torch.log10(((m(I,c).clamp(0,1)-T)**2).mean((1,2,3))+1e-7)).mean().item() for I,T,c in V]),np.mean([(-10*torch.log10(((I-T)**2).mean((1,2,3))+1e-7)).mean().item() for I,T,c in V])
while True:
    f=(time.time()-t0)/60/mins
    if f>=1: break
    for g in opt.param_groups: g['lr']=(1.5e-3 if task=='stars' else 2e-3)*min(1,(it+1)/200)*(.5+.5*math.cos(math.pi*f))+1e-5
    I,T,c=batch(r.choice(rich,12) if task=='stars' and r.random()<.85 else r.integers(0,ntr,12),r); o=net(I.contiguous(memory_format=torch.channels_last),c)
    if task=='stars': w=1+8*((I-T).abs().amax(1,keepdim=True)>.04); loss=((o-T)**2+1e-6).sqrt().mul(w).mean()+.5*(ch(gx(o)-gx(T))+ch(gy(o)-gy(T)))
    else: loss=ch(o-T)+.5*(ch(gx(o)-gx(T))+ch(gy(o)-gy(T)))
    opt.zero_grad(); loss.backward(); torch.nn.utils.clip_grad_norm_(net.parameters(),1.); opt.step(); tl+=loss.item(); it+=1
    d=min(.998,it/(it+50)); 
    for k,v in net.state_dict().items(): ema[k].lerp_(v,1-d)
    if it%500==0: torch.save(ema,task+'.pt'); print(it,round(f,3),round(tl/500,5),'psnr out/in',*[round(x,3) for x in val()],flush=True); tl=0
torch.save(ema,task+'.pt'); print('done',it,val(),flush=True)
