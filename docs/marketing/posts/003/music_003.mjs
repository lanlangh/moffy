// #003 用のオリジナル曲（オルゴール風・10秒）。既存の曲や音源は使わず、計算だけで音を作る。
import fs from 'fs';
const SR=48000, DUR=10, N=SR*DUR;
const L=new Float64Array(N), R=new Float64Array(N);
const hz=m=>440*2**((m-69)/12);
// オルゴールの1音：倍音ごとに消える速さを変える
function box(t,m,v,pan=0){
  const f=hz(m), p=[[1,1,1.5],[2,.32,.8],[3.01,.14,.4],[5.4,.05,.14]], s=Math.round(t*SR);
  for(let i=0;i<SR*3.2&&s+i<N;i++){const x=i/SR,a=Math.min(1,x/.004);let y=0;
    for(const [k,g,d] of p) y+=g*Math.exp(-x/(d*.55))*Math.sin(2*Math.PI*f*k*x);
    y*=a*v; L[s+i]+=y*(1-pan)*.7; R[s+i]+=y*(1+pan)*.7;}
}
// うしろで鳴る、やわらかい和音
function pad(t,len,notes,v){
  const s=Math.round(t*SR),n=Math.round(len*SR);
  for(const [j,m] of notes.entries()) for(let i=0;i<n&&s+i<N;i++){const x=i/SR;
    const e=Math.min(1,x/.5)*Math.min(1,(len-x)/.6), f=hz(m), d=.6*Math.sin(2*Math.PI*.7*x+j);
    const y=v*e*(Math.sin(2*Math.PI*f*x+d*.3)+.18*Math.sin(4*Math.PI*f*x));
    L[s+i]+=y*(j%2?.8:1); R[s+i]+=y*(j%2?1:.8);}
}
const B=.6;
// 前半：アイスが溶ける。さびしげに下りていき、スマホが倒れる音（2.67秒）の前で止まる
[[0,81],[1,77],[2,76],[3,74]].forEach(([b,m],i)=>box(b*B+.02,m,.30-.02*i,i%2?.2:-.2));
pad(0,2.6,[50,57,65],.035);
// 後半：卵が見える。あたたかい和音に変わる
const T=3.05, at=b=>T+b*B;
[[0,72],[.5,77],[1,81],[2,79],[3,77],[4,74],[4.5,77],[5.5,79],[6,76],[7,79],[8,81],[8.5,77]].forEach(([b,m],i)=>box(at(b),m,.27,i%2?.22:-.22));
[[0,53],[1.5,60],[4,58],[5,62],[6,60],[7,64],[8,53],[9,60]].forEach(([b,m])=>box(at(b),m,.17,0));
box(at(9.5),84,.13,.25);
pad(T,2.7,[53,60,69],.035); pad(at(4),1.6,[58,62,65],.032); pad(at(6),1.6,[60,64,67],.032); pad(at(8),10-at(8),[53,60,69],.035);
// 小さな部屋の響き
for(const [d,g] of [[.047,.22],[.083,.17],[.131,.13],[.197,.09]]){const k=Math.round(d*SR);
  for(let i=N-1;i>=k;i--){const l=L[i-k],r=R[i-k];L[i]+=g*r;R[i]+=g*l;}}
let pk=0; for(let i=0;i<N;i++){const f=Math.min(1,(DUR-i/SR)/.5);L[i]*=f;R[i]*=f;pk=Math.max(pk,Math.abs(L[i]),Math.abs(R[i]));}
const g=.7/pk, b=Buffer.alloc(44+N*4);
b.write('RIFF',0);b.writeUInt32LE(36+N*4,4);b.write('WAVEfmt ',8);b.writeUInt32LE(16,16);b.writeUInt16LE(1,20);b.writeUInt16LE(2,22);
b.writeUInt32LE(SR,24);b.writeUInt32LE(SR*4,28);b.writeUInt16LE(4,32);b.writeUInt16LE(16,34);b.write('data',36);b.writeUInt32LE(N*4,40);
for(let i=0;i<N;i++){b.writeInt16LE(Math.round(L[i]*g*32767),44+i*4);b.writeInt16LE(Math.round(R[i]*g*32767),46+i*4);}
fs.writeFileSync(process.argv[2],b); console.log('peak before',pk.toFixed(3));
