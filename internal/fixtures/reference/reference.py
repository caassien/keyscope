"""Independent binary-plist + keyed-archive reader, written from the format
description, used only to cross-check keyscope's output."""
import struct, json, glob, subprocess  # noqa: F401

def load(path):
    d = open(path,'rb').read()
    assert d[:8] == b'bplist00', path
    off_size, ref_size = d[-26], d[-25]
    n, root, tab = struct.unpack('>QQQ', d[-24:])
    offs = [int.from_bytes(d[tab+i*off_size:tab+(i+1)*off_size],'big') for i in range(n)]
    return d, offs, ref_size, root

def hdr(d,o):
    t=d[o]; hi=t>>4; lo=t&15; b=o+1; cnt=lo
    if lo==15:
        t2=d[b]; w=1<<(t2&15); b+=1
        cnt=int.from_bytes(d[b:b+w],'big'); b+=w
    return hi,b,cnt

class UID:
    def __init__(self,n): self.n=n
    def __repr__(self): return f'UID({self.n})'
    def __eq__(self,o): return isinstance(o,UID) and o.n==self.n
    def __hash__(self): return hash(('UID',self.n))

def value(d,offs,ref_size,o):
    hi,b,cnt = hdr(d,o)
    if hi==0: return {0:None,8:False,9:True}[cnt]
    if hi==1:
        nbytes = 1 << cnt          # the nibble is a width exponent
        v=int.from_bytes(d[b:b+nbytes],'big')
        if nbytes==8 and v>=2**63:
            return v - 2**64
        return v
    if hi==2:
        nbytes = 1 << cnt
        return struct.unpack('>d', d[b:b+8])[0] if nbytes==8 else struct.unpack('>f', d[b:b+4])[0]
    if hi==3: return ('date', struct.unpack('>d', d[b:b+8])[0])
    if hi==4: return ('data', d[b:b+cnt].hex())
    if hi==5: return d[b:b+cnt].decode('ascii')
    if hi==6: return d[b:b+cnt*2].decode('utf-16-be')
    if hi==7: return d[b:b+cnt].decode('utf-8')
    if hi==8: return UID(int.from_bytes(d[b:b+cnt+1],'big'))  # nibble is width-1
    if hi in (0xa,0xc):
        return [value(d,offs,ref_size,offs[int.from_bytes(d[b+i*ref_size:b+(i+1)*ref_size],'big')]) for i in range(cnt)]
    if hi==0xd:
        ks=[int.from_bytes(d[b+i*ref_size:b+(i+1)*ref_size],'big') for i in range(cnt)]
        vs=[int.from_bytes(d[b+(cnt+i)*ref_size:b+(cnt+i+1)*ref_size],'big') for i in range(cnt)]
        return {value(d,offs,ref_size,offs[k]): value(d,offs,ref_size,offs[v]) for k,v in zip(ks,vs)}
    raise ValueError(f'tag {hi:x}')

def archive(path):
    d,offs,ref_size,root = load(path)
    top = value(d,offs,ref_size,offs[root])
    # Not every binary plist is a keyed archive; most are just data. Those are
    # returned as the raw tree, which is what a non-archive caller expects.
    if not isinstance(top, dict) or '$objects' not in top:
        return top
    objs = top['$objects']
    def cls(e):
        if isinstance(e,dict) and '$class' in e:
            return objs[e['$class'].n]['$classes'][0]
        return None
    def node(v, depth=0):
        if depth>200: raise RuntimeError('cycle')
        if isinstance(v,UID):
            e = objs[v.n]
            if isinstance(e,str) and e=='$null': return None
            # A scalar sits in $objects as itself, with no $class wrapper.
            if not isinstance(e,dict):
                # A UID whose target is a bare scalar: the scalar is the value.
                return e
            c = cls(e)
            if c in ('NSDictionary','NSMutableDictionary','__NSDictionaryM','__NSDictionaryI'):
                return {node(k,depth+1): node(x,depth+1) for k,x in zip(e['NS.keys'], e['NS.objects'])}
            if c in ('NSArray','NSMutableArray','__NSArrayM','__NSArrayI','NSOrderedSet','NSMutableOrderedSet'):
                return [node(x,depth+1) for x in e['NS.objects']]
            if c in ('NSSet','NSMutableSet','__NSSetI','__NSSetM'):
                return ('set', sorted(str(node(x,depth+1)) for x in e['NS.objects']))
            if c in ('NSString','__NSCFString','NSMutableString'): return e['NS.string']
            if c in ('__NSCFNumber','NSNumber'): return e['NS.number']
            if c=='__NSCFBoolean': return e['NS.number'] != 0
            if c in ('NSData','__NSData','NSMutableData'):
                x = e['NS.data']
                return x if isinstance(x,tuple) and x[0]=='data' else ('data', x)
            if c in ('NSDate','__NSDate'): return ('date', e['NS.time'])
            if c=='NSNull': return None
            if c=='NSUUID':
                h = e['NS.uuidbytes'][1] if isinstance(e['NS.uuidbytes'],tuple) else e['NS.uuidbytes'].lower()
                return ('uuid', f'{h[0:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:32]}')
            if c=='NSURL':
                return ('url', node(e['NS.relative'],depth+1))
            return ('other', c)
        if isinstance(v,dict): return {k: node(x,depth+1) for k,x in v.items()}
        if isinstance(v,list): return [node(x,depth+1) for x in v]
        if isinstance(v,tuple): return v
        return v
    # `$top` normally holds one entry keyed "root", but the key is the
    # archive author's choice; take whatever it is.
    # The root is the entry whose value is a reference; a plain scalar is
    # metadata (an Interface Builder version number sits beside the object
    # data).
    top_map = top['$top']
    roots = {k: node(v) for k,v in top_map.items() if isinstance(v,UID)}
    scalars = {k: v for k,v in top_map.items() if not isinstance(v,UID)}
    first = next(iter(roots))
    return {'root': roots[first], 'roots': roots, 'topScalars': {k: str(v) for k,v in scalars.items()}}

def _key_text(k):
    """A dictionary key as keyscope would write it in JSON.

    keyscope keys a dict by `Node`, and a non-string key is written as the JSON
    text of its value and then quoted. A string key is just the string.
    """
    if isinstance(k, tuple):
        kind = k[0]
        if kind == 'uuid':
            return json.dumps({'uuid': k[1]}, separators=(',',':'))
        if kind == 'data':
            return json.dumps({'data': k[1]}, separators=(',',':'))
        if kind == 'date':
            return json.dumps({'date': k[1]}, separators=(',',':'))
        if kind == 'url':
            return json.dumps({'url': k[1]}, separators=(',',':'))
        if kind == 'other':
            return json.dumps({'unmodelledClass': k[1]}, separators=(',',':'))
    return str(k)

def normalise(x):
    """Reduce both sides to a comparable form."""
    if isinstance(x,dict):
        return {_key_text(k): normalise(v) for k,v in x.items()}
    if isinstance(x,list):
        return [normalise(v) for v in x]
    if isinstance(x,tuple):
        if x[0]=='unsigned': return {'uint': x[1]}
        if x[0]=='data': return {'data': x[1]}
        if x[0]=='date': return {'date': x[1]}
        if x[0]=='uuid': return {'uuid': x[1]}
        if x[0]=='url': return {'url': x[1]}
        if x[0]=='set': return {'set': x[1]}
        if x[0]=='other': return {'unmodelledClass': x[1]}
    return x
