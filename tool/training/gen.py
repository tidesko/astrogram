import numpy as np, sys, os
from scipy.ndimage import gaussian_filter as G, map_coordinates as MC
from multiprocessing import Pool
N=640
kx=np.hypot(np.fft.fftfreq(N)[:,None],np.fft.rfftfreq(N)); kx[0,0]=1
def fb(r,b,lo=1.5/N):
    a=np.fft.irfft2(np.fft.rfft2(r.normal(size=(N,N)))*kx**-b*(kx>lo),s=(N,N)); lo_,hi=np.percentile(a,[1,99]); return np.clip((a-lo_)/(hi-lo_),0,1.15)
def warp(r,a,amp,b=2.2):
    y,x=np.mgrid[0:N,0:N].astype('f4'); return MC(a,[y+(fb(r,b)-.5)*amp,x+(fb(r,b)-.5)*amp],order=1,mode='wrap')
sig=lambda x:1/(1+np.exp(-np.clip(x,-40,40)))
def scene(r):
    def cloud():
        f=fb(r,r.uniform(1.5,2.3)); k=r.integers(4)
        if k==1: f=np.clip(1-np.abs(2*f-1)*r.uniform(1,2.5),0,1)**r.uniform(1,2)       # filaments
        if k==2:                                                                       # ionisation front
            e=warp(r,fb(r,2.3),60)-r.uniform(.35,.65); s=r.uniform(.006,.05); inside=sig(e/s)
            f=inside*(.45+.5*fb(r,1.8))*(1+r.uniform(.5,2)*np.exp(-np.abs(e)/r.uniform(.01,.05)))
        if k==3: f=f*np.clip(1-np.abs(2*fb(r,1.7)-1)*2,.2,1)
        return warp(r,f,r.uniform(0,80)) if r.random()<.6 else f
    a,b=cloud(),cloud()*r.uniform(.2,1)
    ca=np.array([1,r.uniform(.12,.6),r.uniform(.1,.65)]); cb=np.array([r.uniform(.1,.7),1,r.uniform(.7,1.2)])
    if r.random()<.2: ca,cb=r.uniform(.2,1,3),r.uniform(.2,1,3)
    im=ca[:,None,None]*a+cb[:,None,None]*b
    if r.random()<.6:                                                                  # dust
        d=sig((warp(r,fb(r,1.9),50)-r.uniform(.5,.8))/r.uniform(.01,.12)); im*=1-r.uniform(.3,.95)*d
    y,x=np.mgrid[0:N,0:N]/N
    if r.random()<.35:                                                                 # bright core or small round nebula
        s=r.uniform(.02,.25); q=np.hypot(x-r.uniform(.1,.9),(y-r.uniform(.1,.9))*r.uniform(.7,1.4)); im+=r.uniform(.4,2.5)*np.exp(-(q/s)**r.uniform(1,4))*(.5+.5*a)*r.uniform(.5,1,3)[:,None,None]
    im*=r.uniform(.1,.95)/np.percentile(im,99)
    base=r.uniform(.03,.22)*r.uniform(.8,1.2,3); g=1+r.uniform(-.4,.4)*x+r.uniform(-.4,.4)*y
    return np.clip(1-(1-base[:,None,None]*g)*(1-np.clip(im,0,1)),0,.985).astype('f4')
mt=lambda m,x:(m-1)*x/((2*m-1)*x-m)
def stars(r,B):
    m=np.exp(r.uniform(np.log(.003),np.log(.25))); L=mt(1-m,B).astype('f4'); add=np.zeros_like(L)
    n=int(np.exp(r.uniform(np.log(8),np.log(900)))); fw=r.uniform(1.5,4.6); be=r.uniform(2.2,5); el=r.uniform(.85,1.15); th=r.uniform(0,3.14)
    ct,st=np.cos(th),np.sin(th); floor=mt(1-m,.16)-mt(1-m,.12)
    hal=r.random()<.6; hw=r.uniform(4,14); ha=np.exp(r.uniform(np.log(.001),np.log(.03))); u=r.pareto(r.uniform(.5,1.1),n)
    for i in range(n):
        pk=min(floor*(.5+u[i]*2),r.uniform(1,12)); cx,cy=r.uniform(-5,N+5,2); t=r.normal(0,.22); c=np.clip([1+t,1+r.normal(0,.05),1-t],.25,2)
        R=int(min(70,3+fw*(pk/floor*3)**(1/(2*be))*1.3)); 
        if hal and pk>.3: R=70
        x0,x1,y0,y1=max(0,int(cx)-R),min(N,int(cx)+R+1),max(0,int(cy)-R),min(N,int(cy)+R+1)
        if x1<=x0 or y1<=y0: continue
        yy,xx=np.mgrid[y0:y1,x0:x1]; dx,dy=xx-cx,yy-cy; X=(ct*dx+st*dy)*el; Y=(-st*dx+ct*dy)/el; rr=X*X+Y*Y
        a2=(fw/2)**2/(2**(1/be)-1); p=(1+rr/a2)**-be
        if hal and pk>.3: q=np.sqrt(rr)/(fw*hw/3); p=p+ha*(np.exp(-q)+.5*sig((1.5-q)*12))
        p=p*sig((R*.88-np.sqrt(rr))/(R*.05+.3))
        add[:,y0:y1,x0:x1]+=(pk*c)[:,None,None]*p
    S=mt(m,np.clip(L+add,0,1))
    if r.random()<.25: k=r.uniform(.2,.7); S=S+k*(S-np.stack([G(q,1.2) for q in S]))
    return np.clip(S,0,1)
def job(s):
    r=np.random.default_rng(s); out=[]
    B=scene(r)
    for v in range(2):
        S=stars(r,B)
        for _ in range(8):
            y,x=r.integers(0,N-128,2); out.append(np.stack([S[:,y:y+128,x:x+128],B[:,y:y+128,x:x+128]]))
    return (np.array(out)*65535).astype('u2')
if __name__=='__main__':
    os.environ['OMP_NUM_THREADS']='1'; n=int(sys.argv[1])
    a=np.lib.format.open_memmap('data.npy','w+','u2',(n*16,2,3,128,128)); 
    with Pool(2) as p:
        for i,b in enumerate(p.imap(job,range(n),chunksize=4)): a[i*16:i*16+16]=b
    from PIL import Image
    q=a[::max(1,n*16//24)][:24]; W=np.concatenate([np.concatenate([np.concatenate([z[0],z[1]],1) for z in q[k*8:k*8+8]],2) for k in range(3)],1)
    Image.fromarray((W.transpose(1,2,0)>>8).astype('u1')).resize((1536,1152)).save('samples.jpg')
