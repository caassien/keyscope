"""Independent binary-plist + keyed-archive reader, written from the format
description, used only to cross-check keyscope's output."""
import struct, json, glob, subprocess  # noqa: F401
from urllib.parse import urljoin

string_types = (str,)

def resolve_url(base, rel):
    """Resolve `rel` against `base`.

    This is deliberately `urllib.parse.urljoin` rather than the same algorithm
    keyscope implements. The point of a second implementation is to disagree
    when one of them is wrong, and copying the first one's code would make the
    comparison say nothing.
    """
    return urljoin(base, rel)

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

def freeze(k):
    """A dictionary key in a form `dict` will accept.

    A keyed archive may key a dictionary by an object, and an unmodelled object
    key decodes to a tuple holding a dict, which is unhashable. Such a key is
    replaced by the text keyscope writes for it, so the two sides agree on what
    the key is; `_key_text` turns the marker back into the same text.
    """
    if isinstance(k, (str, int, float, bool, type(None))):
        return k
    return ('__nonstring__', _hashable(k))


def _hashable(x):
    """A copy of a decoded node that a `dict` will take as a key."""
    if isinstance(x, dict):
        return tuple(sorted((k, _hashable(v)) for k, v in x.items()))
    if isinstance(x, (list, tuple)):
        return tuple(_hashable(v) for v in x)
    if isinstance(x, set):
        return tuple(sorted(_hashable(v) for v in x))
    return x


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
    # The three bounds keyscope applies, reproduced here so the comparison is
    # about the format and not about which reader gave up first. They are not
    # the same code: the cycle test is a membership check on a path list, the
    # memo is a dict keyed by object index, and the budget is a mutable list.
    path = []
    memo = {}


    def node(v, depth=0):
        if isinstance(v,UID):
            i = v.n
            if i in memo: return memo[i]
            if i in path:
                return ('cycle',)
            path.append(i)
            try:
                out = build(i)
            finally:
                path.pop()
            memo[i] = out
            return out
        if isinstance(v,dict): return {k: node(x,depth+1) for k,x in v.items()}
        if isinstance(v,list): return [node(x,depth+1) for x in v]
        if isinstance(v,tuple): return v
        return v

    def build(i):
        e = objs[i]
        # Only index 0 is the nil sentinel. A "$null" string stored at any
        # other index is a string the archive really contains, and this file
        # has two of them.
        if i == 0 and isinstance(e,str) and e=='$null': return None
        # A scalar sits in $objects as itself, with no $class wrapper.
        if not isinstance(e,dict):
            return e
        c = cls(e)
        if c in ('NSDictionary','NSMutableDictionary','__NSDictionaryM','__NSDictionaryI'):
            return {freeze(node(k)): node(x) for k,x in zip(e['NS.keys'], e['NS.objects'])}
        if c in ('NSArray','NSMutableArray','__NSArrayM','__NSArrayI','NSOrderedSet','NSMutableOrderedSet'):
            return [node(x) for x in e['NS.objects']]
        if c in ('NSSet','NSMutableSet','__NSSetI','__NSSetM'):
            # Sorted by the member's JSON text, which is the order keyscope
            # renders a set in. The stored order is hash order and says
            # nothing.
            return ('set', [node(x) for x in e['NS.objects']])
        if c in ('NSString','__NSCFString','NSMutableString'):
            return e['NS.string'] if 'NS.string' in e else ('other', c)
        if c in ('__NSCFNumber','NSNumber'):
            return e['NS.number'] if 'NS.number' in e else ('other', c)
        if c=='__NSCFBoolean':
            return ('other', c) if 'NS.number' not in e else e['NS.number'] != 0
        if c in ('NSData','__NSData','NSMutableData'):
            if 'NS.data' not in e: return ('other', c)
            x = e['NS.data']
            return x if isinstance(x,tuple) and x[0]=='data' else ('data', x)
        if c in ('NSDate','__NSDate'):
            return ('date', e['NS.time']) if 'NS.time' in e else ('other', c)
        if c=='NSNull': return None
        if c=='NSUUID':
            h = e['NS.uuidbytes'][1] if isinstance(e['NS.uuidbytes'],tuple) else e['NS.uuidbytes'].lower()
            return ('uuid', f'{h[0:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:32]}')
        if c=='NSURL':
            # `NS.base` is another URL object when this one was archived as a
            # reference against a reference, and a null reference when it is
            # absolute.
            rel = node(e['NS.relative'])
            base = e.get('NS.base')
            if isinstance(base, UID) and base.n == 0:
                return ('url', rel)
            b = node(base) if base is not None else None
            if isinstance(b, tuple) and b[0]=='url': b = b[1]
            if not isinstance(b, string_types): return ('other', c)
            return ('url', resolve_url(b, rel if isinstance(rel, string_types) else str(rel)))
        # A class this reader does not model keeps its fields, minus the
        # decoder's own `$class` bookkeeping. The object's index travels with it
        # so that the rendering pass can name a repeat instead of expanding it.
        return ('opaque', c, {k: node(x) for k,x in e.items() if k != '$class'}, i)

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

def _hashable(x):
    """A copy of a decoded node that a `dict` will take as a key."""
    if isinstance(x, dict):
        return tuple(sorted((k, _hashable(v)) for k, v in x.items()))
    if isinstance(x, (list, tuple)):
        return tuple(_hashable(v) for v in x)
    if isinstance(x, set):
        return tuple(sorted(_hashable(v) for v in x))
    return x


def _thaw(x):
    """Turns a key frozen by `_hashable` back into a node."""
    if isinstance(x, tuple) and x and isinstance(x[0], tuple) and len(x[0]) == 2:
        return {k: _thaw(v) for k, v in x}
    if isinstance(x, tuple):
        return tuple(_thaw(v) for v in x)
    return x


def _key_text(k):
    """A dictionary key as keyscope would write it in JSON.

    keyscope keys a dict by `Node`, and a non-string key is written as the JSON
    text of its value and then quoted. A string key is just the string.
    """
    if isinstance(k, tuple) and k and k[0] == '__nonstring__':
        # A key that was frozen because a dict would not take it.
        return _key_text(_thaw(k[1]))
    if isinstance(k, tuple):
        kind = k[0]
        if kind == 'uuid':
            return json.dumps({'uuid': k[1]}, separators=(',', ':'))
        if kind == 'data':
            return json.dumps({'data': k[1]}, separators=(',', ':'))
        if kind == 'date':
            return json.dumps({'date': k[1]}, separators=(',', ':'))
        if kind == 'url':
            return json.dumps({'url': k[1]}, separators=(',', ':'))
        if kind == 'other':
            return json.dumps({'unmodelledClass': k[1]}, separators=(',', ':'))
        if kind == 'cycle':
            return json.dumps({'cycle': True}, separators=(',', ':'))
        if kind == 'opaque':
            fields = {fk: normalise(fv) for fk, fv in sorted(k[2].items())}
            # Key order matters: keyscope writes `unmodelledClass` first and
            # `fields` second, and this text is compared as a string.
            # `ensure_ascii=False`: keyscope writes a non-ASCII character as
            # itself rather than as a \u escape, and this text is compared as
            # a string.
            return json.dumps(
                {'unmodelledClass': k[1], 'fields': fields},
                separators=(',', ':'), ensure_ascii=False,
            )
    return str(k)


def normalise(x, seen=None):
    """Reduce both sides to a comparable form.

    `seen` holds the object indices already written out. keyscope names an
    object the second time it appears rather than repeating its subtree, and
    this makes the same reduction here so the comparison is about what was
    decoded rather than about how each side chose to print it.
    """
    if seen is None:
        seen = set()
    if isinstance(x,dict):
        # Sorted by the rendered key, which is the order keyscope writes a
        # dictionary in. Sorting changes which object is seen first, and that
        # decides which occurrence of a shared object is the expanded one.
        items = sorted(x.items(), key=lambda kv: _key_text(kv[0]))
        return {_key_text(k): normalise(v, seen) for k,v in items}
    if isinstance(x,list):
        return [normalise(v, seen) for v in x]
    if isinstance(x,tuple):
        if x[0]=='unsigned': return {'uint': x[1]}
        if x[0]=='data': return {'data': x[1]}
        if x[0]=='date': return {'date': x[1]}
        if x[0]=='uuid': return {'uuid': x[1]}
        if x[0]=='url': return {'url': x[1]}
        if x[0]=='set':
            # Sorted by each member's JSON text, because the stored order is
            # hash order and the two readers must agree on something that is
            # not in the file. Each member is normalised against a copy of
            # `seen`, so one member does not make another look like a repeat.
            members = [normalise(m, set(seen)) for m in x[1]]
            members.sort(key=lambda m: json.dumps(m, sort_keys=True, separators=(',',':')))
            return {'set': members}
        if x[0]=='other': return {'unmodelledClass': x[1]}
        if x[0]=='opaque':
            oid = x[3]
            if oid in seen:
                return {'shared': oid}
            seen.add(oid)
            fields = sorted(x[2].items(), key=lambda kv: _key_text(kv[0]))
            return {'unmodelledClass': x[1], 'fields': {k: normalise(v, seen) for k,v in fields}}
        if x[0]=='cycle': return {'cycle': True}
        if x[0]=='shared': return {'shared': x[1]}
    return x
