import numpy as np, wave, subprocess, os
SR=44100
def n_(s): return f"sounds_new/{s}"
def save(name, x, rms_db, ceiling=0.97, mp3=True):
    x=x.copy(); f=int(0.004*SR)
    x[:f]*=np.linspace(0,1,f); x[-f:]*=np.linspace(1,0,f)
    x=x*(10**(rms_db/20)/np.sqrt(np.mean(x**2)))
    p=np.abs(x).max()
    if p>ceiling: x=x/p*ceiling
    p=n_(name)+'.wav'
    w=wave.open(p,'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
    w.writeframes((np.clip(x,-1,1)*32767).astype('<i2').tobytes()); w.close()
    if mp3: subprocess.run(['ffmpeg','-y','-loglevel','error','-i',p,'-b:a','128k',p.replace('.wav','.mp3')],check=True)
    print(f"{name:14s} {len(x)/SR:5.2f}s  peak={np.abs(x).max():.2f}")
    return x

def bell(f, dur, decay, amp=1.0, bright=0.25):
    t=np.arange(int(dur*SR))/SR
    y=np.sin(2*np.pi*f*t)*np.exp(-t/decay)
    y+=bright*np.sin(2*np.pi*f*2.01*t)*np.exp(-t/(decay*0.6))
    y+=0.06*np.sin(2*np.pi*f*3.02*t)*np.exp(-t/(decay*0.4))
    a=int(0.003*SR); y[:a]*=np.linspace(0,1,a)
    return amp*y

def piano(f, dur, amp=1.0, decay=1.1, vel=1.0):
    t=np.arange(int(dur*SR))/SR
    y=np.zeros_like(t)
    for n in range(1,9):
        d=decay/(1+0.55*(n-1))
        y+= (1/n**1.7)*np.sin(2*np.pi*f*n*t)*np.exp(-t/d)
    a=int(0.004*SR); y[:a]*=np.linspace(0,1,a)
    return amp*vel*y

def pad(freqs, dur, amp=1.0):
    t=np.arange(int(dur*SR))/SR
    y=np.zeros_like(t)
    for f in freqs:
        for det in (-0.6,0,0.6):
            y+=np.sin(2*np.pi*(f+det)*t+np.random.rand()*6)
    y/= (len(freqs)*3)
    a=int(0.5*SR)
    env=np.ones_like(t); env[:a]=np.linspace(0,1,a); env[-a:]=np.linspace(1,0,a)
    return amp*y*env

def mix(total, events):
    """events: (t0, signal)"""
    out=np.zeros(int(total*SR))
    for t0,s in events:
        i=int(t0*SR); j=min(len(out), i+len(s)); out[i:j]+=s[:j-i]
    return out

# 1) 收到消息：两声木质"叮咚"，短、干净
n1 = mix(0.75, [(0.00, bell(1318.51,0.55,0.17,1.0,0.22)),
                (0.115,bell(1046.50,0.62,0.23,0.85,0.18)),
                (0.115,bell(2093.00,0.45,0.12,0.12,0.0))])
for d,g in [(0.075,0.14),(0.13,0.08),(0.20,0.045)]:
    n1[int(d*SR):]+=g*n1[:len(n1)-int(d*SR)]
save('notif_wechat', n1, -18)

# 2) 发送：极轻的一下"嗒"，几乎察觉不到
s1 = mix(0.16, [(0.0, bell(1046.50,0.15,0.035,1.0,0.1))])
save('send_wechat', s1, -24)

# 3) 来电：轻柔钢琴分解和弦，20 秒可无缝循环
BPM=96; beat=60/BPM; bar=beat*4
chords=[('C',[261.63,329.63,392.00,523.25]),
        ('G',[196.00,246.94,392.00,493.88]),
        ('Am',[220.00,261.63,329.63,440.00]),
        ('F',[174.61,220.00,261.63,349.23])]
ev=[]; t=0
for rep in range(2):
    for name,ch in chords:
        # 低音
        ev.append((t, piano(ch[0]/2, bar*1.1, 0.55, 1.6, 0.9)))
        # 分解
        for k,idx in enumerate([0,1,2,3,2,1,2,3]):
            ev.append((t+k*beat*0.5, piano(ch[idx], beat*2.2, 0.42, 0.95, 0.85 if k%2 else 1.0)))
        # 铺底
        ev.append((t, pad([ch[0],ch[2]], bar, 0.22)))
        t+=bar
# 一条很轻的旋律线，隔拍出现
mel=[(1.0*beat,880.00),(3.0*beat,783.99),(5.0*beat,659.25),(7.0*beat,783.99)]
for b,fr in mel:
    ev.append((b, bell(fr,1.6,0.55,0.14,0.12)))
    ev.append((b+bar*4, bell(fr,1.6,0.55,0.12,0.12)))
r1=mix(20.0, ev)
save('ring_wechat', r1, -20)
