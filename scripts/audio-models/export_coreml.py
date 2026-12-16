"""Serialize the original trained 16→24→16 network to Core ML neural-network format.
Uses the published Core ML protobuf field numbers; no download, coremltools or
paid service required. The generated model must still pass Apple compilation and
numerical parity tests. Inputs are normalized features, not raw PCM.
Spec: https://apple.github.io/coremltools/mlmodel/Format/Model.html
      https://apple.github.io/coremltools/mlmodel/Format/NeuralNetwork.html
      https://apple.github.io/coremltools/mlmodel/Format/FeatureTypes.html
"""
from pathlib import Path
import hashlib, json, re, struct
ROOT = Path(__file__).resolve().parent
CORE = ROOT.parents[1] / "ChaiMusicCore/Sources/ChaiMusicCore"

def varint(n):
    if n < 0: raise ValueError(n)
    out = bytearray()
    while n >= 128:
        out.append((n & 127) | 128); n >>= 7
    out.append(n); return bytes(out)

def integer(field, n): return varint(field << 3) + varint(n)
def message(field, value): return varint(field << 3 | 2) + varint(len(value)) + value
def string(field, value): return message(field, value.encode())
def floats(values): return message(1, struct.pack('<' + 'f'*len(values), *values))

def weights():
    source=(CORE/'Playback/AACBandEstimator.swift').read_text()
    result={}
    for name,count in [('w1',384),('b1',24),('w2',384),('b2',16)]:
        match=re.search(r'static let '+name+r': \[Float\] = \[([^\]]+)\]', source)
        if not match: raise ValueError('Missing '+name)
        values=[float(v) for v in match[1].split(',')]
        if len(values)!=count: raise ValueError('Invalid '+name)
        result[name]=values
    return result

def feature(name,n):
    array=message(1,varint(n))+integer(2,65568) # rank 1 Float32
    return string(1,name)+message(3,message(5,array))

def layer(name,src,dst,kind,params): return string(1,name)+string(2,src)+string(3,dst)+message(kind,params)
def dense(n,m,w,b): return integer(1,n)+integer(2,m)+integer(10,1)+message(20,floats(w))+message(21,floats(b))
def encode(w):
    desc=message(1,feature('features',16))+message(10,feature('correction',16))
    desc+=message(100,string(1,'ChaiMusic synthetic AAC relative spectral estimator; features only')+string(2,'2.0.0')+string(3,'ChaiMusic'))
    network=message(1,layer('hidden','features','preactivation',140,dense(16,24,w['w1'],w['b1'])))
    network+=message(1,layer('tanh','preactivation','hidden',130,message(30,b'')))
    network+=message(1,layer('output','hidden','correction',140,dense(24,16,w['w2'],w['b2'])))
    network+=integer(5,1) # exact array mapping
    return integer(1,4)+message(2,desc)+message(500,network)

def parse_fields(data):
    # A small independent wire decoder for structural/weight round-trip checks.
    i=0; out={}
    def readvar():
        nonlocal i
        n=0; shift=0
        while True:
            v=data[i];i+=1;n|=(v&127)<<shift
            if v<128:return n
            shift+=7
    while i<len(data):
        key=readvar(); typ=key&7
        if typ==0: value=readvar()
        elif typ==2:
            size=readvar();value=data[i:i+size];i+=size
            if len(value)!=size: raise ValueError('truncated')
        else: raise ValueError('unexpected wire type')
        out.setdefault(key>>3,[]).append(value)
    return out

def validate(blob, w):
    top=parse_fields(blob); assert top[1]==[4]
    desc=parse_fields(top[2][0]); assert parse_fields(desc[1][0])[1]==[b'features']; assert parse_fields(desc[10][0])[1]==[b'correction']
    nn=parse_fields(top[500][0]); assert len(nn[1])==3 and nn[5]==[1]
    for layer_bytes,wn,bn,n,m in [(nn[1][0],'w1','b1',16,24),(nn[1][2],'w2','b2',24,16)]:
        params=parse_fields(parse_fields(layer_bytes)[140][0]); assert params[1]==[n] and params[2]==[m] and params[10]==[1]
        for tag,name in [(20,wn),(21,bn)]:
            expected=struct.pack('<'+'f'*len(w[name]),*w[name]); assert parse_fields(params[tag][0])[1][0]==expected
    assert parse_fields(parse_fields(nn[1][1])[130][0])[30]==[b'']

if __name__=='__main__':
    w=weights(); data=encode(w);validate(data,w)
    out=CORE/'Resources/AACBandModel.mlmodel';out.parent.mkdir(exist_ok=True);out.write_bytes(data)
    report={'size':len(data),'sha256':hashlib.sha256(data).hexdigest(),'verification':'wire structure and exact float32 weights only; Apple coremlcompiler and runtime prediction not yet verified'}
    (ROOT/'coreml-model-metrics.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report,indent=2))
