"""Differential test of x87core against the host FPU.
usage: python -I test_x87.py [filter] [count-per-op] [seed]"""
import os, sys, struct, random, subprocess
from fractions import Fraction
from decimal import Decimal, getcontext
getcontext().prec = 130

HERE = os.path.dirname(os.path.abspath(__file__))
SCR = os.environ.get('X87_SCRATCH', HERE)
NASM = os.environ.get('NASM', 'nasm')
VSZ, OSZ = 256, 456

rnd = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)

# --------------------------------------------------------------------------- values
def ext(sign, exp, mant):
    return struct.pack('<QH', mant & (2**64 - 1), (sign << 15) | exp)

def rnd_mant():
    return (1 << 63) | rnd.getrandbits(63)

def rnd_ext(kind=None, erange=40):
    k = kind or rnd.choices(['norm', 'norm', 'norm', 'norm', 'int', 'zero', 'inf', 'qnan', 'snan',
                             'den', 'big', 'tiny', 'short'],
                            [30, 30, 10, 10, 6, 3, 2, 1, 1, 2, 2, 2, 4])[0]
    s = rnd.getrandbits(1)
    if k == 'norm':
        return ext(s, 16383 + rnd.randint(-erange, erange), rnd_mant())
    if k == 'short':                                    # few significant bits
        return ext(s, 16383 + rnd.randint(-10, 10), (1 << 63) | (rnd.getrandbits(8) << 55))
    if k == 'int':
        v = rnd.randint(1, 1000)
        e = v.bit_length() - 1
        return ext(s, 16383 + e, v << (63 - e))
    if k == 'zero':
        return ext(s, 0, 0)
    if k == 'inf':
        return ext(s, 0x7FFF, 1 << 63)
    if k == 'qnan':
        return ext(s, 0x7FFF, (3 << 62) | rnd.getrandbits(40))
    if k == 'snan':
        return ext(s, 0x7FFF, (1 << 63) | (rnd.getrandbits(40) + 1))
    if k == 'den':
        return ext(s, 0, rnd.getrandbits(rnd.randint(1, 63)) | 1)
    if k == 'big':
        return ext(s, 0x7FFE - rnd.randint(0, 40), rnd_mant())
    if k == 'tiny':
        return ext(s, rnd.randint(1, 40), rnd_mant())
    if k == 'pden':
        return ext(s, 0, rnd_mant())
    if k == 'unnorm':
        return ext(s, rnd.randint(1, 0x7FFE), rnd.getrandbits(62))
    raise ValueError(k)

def tag_of(b):
    m, se = struct.unpack('<QH', b)
    e = se & 0x7FFF
    if e == 0:
        return 1 if m == 0 else 2
    if e == 0x7FFF or not (m >> 63):
        return 2
    return 0

def rnd_f32():
    k = rnd.choices(['norm', 'zero', 'inf', 'nan', 'den', 'int'], [70, 4, 3, 4, 6, 13])[0]
    s = rnd.getrandbits(1) << 31
    if k == 'norm':
        return s | (rnd.randint(1, 254) << 23) | rnd.getrandbits(23)
    if k == 'zero':
        return s
    if k == 'inf':
        return s | 0x7F800000
    if k == 'nan':
        return s | 0x7F800000 | (rnd.getrandbits(22) + 1) | (rnd.getrandbits(1) << 22)
    if k == 'den':
        return s | (rnd.getrandbits(23) | 1)
    return struct.unpack('<I', struct.pack('<f', float(rnd.randint(-1000, 1000))))[0]

def rnd_f64():
    k = rnd.choices(['norm', 'zero', 'inf', 'nan', 'den', 'int'], [70, 4, 3, 4, 6, 13])[0]
    s = rnd.getrandbits(1) << 63
    if k == 'norm':
        e = rnd.choice([rnd.randint(1, 2046), rnd.randint(1000, 1050)])
        return s | (e << 52) | rnd.getrandbits(52)
    if k == 'zero':
        return s
    if k == 'inf':
        return s | (0x7FF << 52)
    if k == 'nan':
        return s | (0x7FF << 52) | (rnd.getrandbits(51) + 1) | (rnd.getrandbits(1) << 51)
    if k == 'den':
        return s | (rnd.getrandbits(52) | 1)
    return struct.unpack('<Q', struct.pack('<d', float(rnd.randint(-10**6, 10**6))))[0]

def rnd_int(bits):
    k = rnd.random()
    if k < 0.1:
        return rnd.choice([0, 1, -1, -(1 << (bits - 1)), (1 << (bits - 1)) - 1])
    if k < 0.5:
        return rnd.randint(-1000, 1000)
    return rnd.randint(-(1 << (bits - 1)), (1 << (bits - 1)) - 1)

def rnd_bcd():
    d = [rnd.randint(0, 9) for _ in range(18)]
    b = bytes((d[2 * i + 1] << 4) | d[2 * i] for i in range(9))
    return b + bytes([rnd.choice([0, 0x80])])

# --------------------------------------------------------------------------- area
def make_area(nregs, values=None, cw=None, top=None):
    if cw is None:
        rc = rnd.randint(0, 3)
        pc = rnd.choice([0, 2, 3, 3])
        mask = rnd.getrandbits(6) if os.environ.get('X87_UNMASK') else 0x3F
        cw = 0x1040 | mask | (rc << 10) | (pc << 8)
    if top is None:
        top = rnd.randint(0, 7)
    regs = []
    for i in range(8):
        if values and i < len(values):
            regs.append(values[i])
        else:
            regs.append(rnd_ext())
    tw = 0
    for i in range(8):
        p = (top + i) & 7
        t = tag_of(regs[i]) if i < nregs else 3
        tw |= t << (2 * p)
    sw = top << 11
    return struct.pack('<IIIIIII', cw, sw, tw, 0, 0, 0, 0) + b''.join(regs)

def vector(code, area, mem=b'', eax=0):
    assert len(code) <= 15
    c = code + b'\x90' * (15 - len(code)) + b'\xc3'
    mem = mem + bytes(112 - len(mem))
    v = c + area + mem + struct.pack('<I', eax)
    return v + bytes(VSZ - len(v))

# --------------------------------------------------------------------------- ops
M = lambda op, r: bytes([op, (r << 3) | 6])          # [esi]
R = lambda op, b: bytes([op, b])

def gen_arith_mem(op, r, n):
    out = []
    for _ in range(n):
        nregs = rnd.randint(0, 8) if rnd.random() < 0.1 else rnd.randint(1, 8)
        if op == 0xD8:
            mem = struct.pack('<I', rnd_f32())
        elif op == 0xDC:
            mem = struct.pack('<Q', rnd_f64())
        elif op == 0xDA:
            mem = struct.pack('<i', rnd_int(32))
        else:
            mem = struct.pack('<h', rnd_int(16))
        out.append(vector(M(op, r), make_area(nregs), mem))
    return out

def gen_reg(op, b, n, minregs=2):
    out = []
    for _ in range(n):
        nregs = rnd.randint(0, 8) if rnd.random() < 0.1 else rnd.randint(minregs, 8)
        out.append(vector(R(op, b), make_area(nregs)))
    return out

def gen_load(code, memf, n):
    return [vector(code, make_area(rnd.randint(0, 8)), memf()) for _ in range(n)]

def gen_store(code, n):
    return [vector(code, make_area(rnd.randint(1, 8) if rnd.random() > 0.05 else 0),
                   bytes(rnd.getrandbits(8) for _ in range(16))) for _ in range(n)]

def gen_unary(code, n, gen=None):
    out = []
    for _ in range(n):
        nregs = rnd.randint(1, 7) if rnd.random() > 0.03 else 0
        vals = [gen() if gen else rnd_ext()] + [rnd_ext() for _ in range(7)]
        out.append(vector(code, make_area(nregs, vals)))
    return out

def gen_binary(code, n, gx=None, gy=None):
    out = []
    for _ in range(n):
        nregs = rnd.randint(2, 6) if rnd.random() > 0.03 else rnd.randint(0, 1)
        vals = [gx() if gx else rnd_ext(), gy() if gy else rnd_ext()] + [rnd_ext() for _ in range(6)]
        out.append(vector(code, make_area(nregs, vals)))
    return out

def env_mem(save):
    a = make_area(rnd.randint(0, 8))
    return a if save else a[:28]

def fnum(v):
    return lambda: ext(rnd.getrandbits(1), 16383 + rnd.randint(-v, v), rnd_mant())

def small_trig():
    k = rnd.random()
    if k < 0.6:
        return ext(rnd.getrandbits(1), 16383 + rnd.randint(-8, 4), rnd_mant())
    if k < 0.9:
        return ext(rnd.getrandbits(1), 16383 + rnd.randint(4, 20), rnd_mant())
    return rnd_ext()

def unit():                                    # |x| <= 1 for F2XM1
    if rnd.random() < 0.1:
        return rnd_ext()
    return ext(rnd.getrandbits(1), 16383 - rnd.randint(1, 30), rnd_mant())

def pos():
    if rnd.random() < 0.15:
        return rnd_ext()
    return ext(0, 16383 + rnd.randint(-60, 60), rnd_mant())

def lp1():
    if rnd.random() < 0.1:                     # out of range but > -1
        while True:
            b = rnd_ext()
            v = ext_val(b)
            if v is None or v > -1:
                return b
    return ext(rnd.getrandbits(1), 16383 - rnd.randint(2, 40), rnd_mant())

TESTS = {}
def T(name, fn, tol=0, sw_mask=0xFFFF):
    TESTS[name] = (fn, tol, sw_mask)

for op, nm in ((0xD8, 'f32'), (0xDC, 'f64'), (0xDA, 'i32'), (0xDE, 'i16')):
    for r, on in enumerate(['add', 'mul', 'com', 'comp', 'sub', 'subr', 'div', 'divr']):
        T(f'{on}_{nm}', lambda n, op=op, r=r: gen_arith_mem(op, r, n))
for r, on in enumerate(['add', 'mul', 'com', 'comp', 'sub', 'subr', 'div', 'divr']):
    T(f'{on}_st0_sti', lambda n, r=r: [v for i in range(8) for v in gen_reg(0xD8, 0xC0 | r << 3 | i, max(1, n // 8))])
    T(f'{on}_sti_st0', lambda n, r=r: [v for i in range(8) for v in gen_reg(0xDC, 0xC0 | r << 3 | i, max(1, n // 8))])
    if r != 3:
        T(f'{on}p_sti_st0', lambda n, r=r: [v for i in range(8) for v in gen_reg(0xDE, 0xC0 | r << 3 | i, max(1, n // 8))])
T('fcompp', lambda n: gen_reg(0xDE, 0xD9, n))
T('fucompp', lambda n: gen_reg(0xDA, 0xE9, n))
T('fucom', lambda n: [v for i in range(8) for v in gen_reg(0xDD, 0xE0 | i, max(1, n // 8))])
T('fucomp', lambda n: [v for i in range(8) for v in gen_reg(0xDD, 0xE8 | i, max(1, n // 8))])
T('fld_m32', lambda n: gen_load(M(0xD9, 0), lambda: struct.pack('<I', rnd_f32()), n))
T('fld_m64', lambda n: gen_load(M(0xDD, 0), lambda: struct.pack('<Q', rnd_f64()), n))
T('fld_m80', lambda n: gen_load(M(0xDB, 5), lambda: rnd_ext(), n))
T('fild_m16', lambda n: gen_load(M(0xDF, 0), lambda: struct.pack('<h', rnd_int(16)), n))
T('fild_m32', lambda n: gen_load(M(0xDB, 0), lambda: struct.pack('<i', rnd_int(32)), n))
T('fild_m64', lambda n: gen_load(M(0xDF, 5), lambda: struct.pack('<q', rnd_int(64)), n))
T('fbld', lambda n: gen_load(M(0xDF, 4), rnd_bcd, n))
for code, nm in ((M(0xD9, 2), 'fst_m32'), (M(0xD9, 3), 'fstp_m32'), (M(0xDD, 2), 'fst_m64'),
                 (M(0xDD, 3), 'fstp_m64'), (M(0xDB, 7), 'fstp_m80'), (M(0xDF, 2), 'fist_m16'),
                 (M(0xDF, 3), 'fistp_m16'), (M(0xDB, 2), 'fist_m32'), (M(0xDB, 3), 'fistp_m32'),
                 (M(0xDF, 7), 'fistp_m64'), (M(0xDF, 6), 'fbstp')):
    T(nm, lambda n, code=code: gen_store(code, n))
T('fld_sti', lambda n: [v for i in range(8) for v in gen_reg(0xD9, 0xC0 | i, max(1, n // 8), 1)])
T('fxch', lambda n: [v for i in range(8) for v in gen_reg(0xD9, 0xC8 | i, max(1, n // 8), 1)])
T('fst_sti', lambda n: [v for i in range(8) for v in gen_reg(0xDD, 0xD0 | i, max(1, n // 8), 1)])
T('fstp_sti', lambda n: [v for i in range(8) for v in gen_reg(0xDD, 0xD8 | i, max(1, n // 8), 1)])
T('ffree', lambda n: [v for i in range(8) for v in gen_reg(0xDD, 0xC0 | i, max(1, n // 8), 1)])
T('fchs', lambda n: gen_unary(R(0xD9, 0xE0), n))
T('fabs', lambda n: gen_unary(R(0xD9, 0xE1), n))
T('ftst', lambda n: gen_unary(R(0xD9, 0xE4), n))
T('fxam', lambda n: gen_unary(R(0xD9, 0xE5), n, lambda: rnd_ext(rnd.choice(['norm', 'zero', 'inf', 'qnan', 'den', 'pden', 'unnorm']))))
for i, nm in enumerate(['fld1', 'fldl2t', 'fldl2e', 'fldpi', 'fldlg2', 'fldln2', 'fldz']):
    T(nm, lambda n, i=i: gen_reg(0xD9, 0xE8 | i, n, 0))
T('fsqrt', lambda n: gen_unary(R(0xD9, 0xFA), n))
T('frndint', lambda n: gen_unary(R(0xD9, 0xFC), n, fnum(70)))
T('fscale', lambda n: gen_binary(R(0xD9, 0xFD), n, None, fnum(5)))
T('fxtract', lambda n: gen_unary(R(0xD9, 0xF4), n))
T('fprem', lambda n: gen_binary(R(0xD9, 0xF8), n, fnum(80), fnum(20)))
T('fprem1', lambda n: gen_binary(R(0xD9, 0xF5), n, fnum(80), fnum(20)))
T('fincstp', lambda n: gen_reg(0xD9, 0xF7, n, 0))
T('fdecstp', lambda n: gen_reg(0xD9, 0xF6, n, 0))
T('fnstsw_ax', lambda n: gen_reg(0xDF, 0xE0, n, 0))
T('fnstsw_m', lambda n: gen_load(M(0xDD, 7), lambda: b'', n))
T('fnstcw', lambda n: gen_load(M(0xD9, 7), lambda: b'', n))
T('fldcw', lambda n: gen_load(M(0xD9, 5), lambda: struct.pack('<H', 0x103F | rnd.getrandbits(4) << 8 | rnd.getrandbits(2) << 10), n))
T('fnclex', lambda n: gen_reg(0xDB, 0xE2, n, 0))
T('fninit', lambda n: gen_reg(0xDB, 0xE3, n, 0))
T('fnstenv', lambda n: gen_load(M(0xD9, 6), lambda: b'', n))
T('fldenv', lambda n: gen_load(M(0xD9, 4), lambda: env_mem(False), n))
T('fnsave', lambda n: gen_load(M(0xDD, 6), lambda: b'', n))
T('frstor', lambda n: gen_load(M(0xDD, 4), lambda: env_mem(True), n))
def gen_ea(n, reg):
    """FLD m32 (reg 0), FST m32 (reg 2) or FNSTENV (reg 6) through disp8/disp32 and SIB
    forms (base EBX/ESI/EDI, index EAX). Every access stays inside the 112-byte memory
    operand: the harness keeps its output buffer right behind it."""
    lim = 112 - (28 if reg == 6 else 4)
    out = []
    for _ in range(n):
        base = rnd.choice([3, 6, 7])
        mod = rnd.choice([1, 2])
        if rnd.random() < 0.5:                          # plain [base+disp]
            disp = rnd.randint(0, lim)
            code = bytes([0xD9, (mod << 6) | (reg << 3) | base])
            eax = rnd.getrandbits(32)
        else:
            scale = rnd.randint(0, 3)
            idx = rnd.choice([0, 4])                    # EAX or none
            k = rnd.randint(0, lim >> scale)
            disp = rnd.randint(0, lim - (k << scale)) if idx == 0 else rnd.randint(0, lim)
            eax = k if idx == 0 else rnd.getrandbits(32)
            mod = rnd.choice([0, 1, 2]) if disp == 0 else rnd.choice([1, 2])
            code = bytes([0xD9, (mod << 6) | (reg << 3) | 4, (scale << 6) | (idx << 3) | base])
        if mod == 1:
            code += bytes([disp])
        elif mod == 2:
            code += struct.pack('<i', disp)
        mem = b''.join(struct.pack('<I', rnd_f32()) for _ in range(28))
        out.append(vector(code, make_area(rnd.randint(1, 7)), mem, eax))
    return out

T('ea_fld', lambda n: gen_ea(n, 0))
T('ea_fst', lambda n: gen_ea(n, 2))
T('ea_fstenv', lambda n: gen_ea(n, 6))

TRANS = 0x3FFF & ~(PE := 0x20) & ~0x200       # ignore P and C1
T('fsin', lambda n: gen_unary(R(0xD9, 0xFE), n, small_trig), 8, TRANS)
T('fcos', lambda n: gen_unary(R(0xD9, 0xFF), n, small_trig), 8, TRANS)
T('fsincos', lambda n: gen_unary(R(0xD9, 0xFB), n, small_trig), 8, TRANS)
T('fptan', lambda n: gen_unary(R(0xD9, 0xF2), n, small_trig), 8, TRANS)
T('fpatan', lambda n: gen_binary(R(0xD9, 0xF3), n), 8, TRANS)
T('f2xm1', lambda n: gen_unary(R(0xD9, 0xF0), n, unit), 8, TRANS)
T('fyl2x', lambda n: gen_binary(R(0xD9, 0xF1), n, pos), 8, TRANS)
T('fyl2xp1', lambda n: gen_binary(R(0xD9, 0xF9), n, lp1), 8, TRANS)

# --------------------------------------------------------------------------- run/compare
def ext_val(b):
    m, se = struct.unpack('<QH', b)
    e = se & 0x7FFF
    if e == 0x7FFF:
        return None
    v = Fraction(m) * Fraction(2) ** ((e or 1) - 16383 - 63)
    return -v if se & 0x8000 else v

def ulps(a, b):
    if a == b:
        return 0
    va, vb = ext_val(a), ext_val(b)
    if va is None or vb is None:
        return 1 << 30
    m, se = struct.unpack('<QH', a)
    e = (se & 0x7FFF) or 1
    ulp = Fraction(2) ** (e - 16383 - 63)
    return min(abs(va - vb) / ulp, abs(va - vb) / Fraction(2) ** -63)

# ----- exact references for the transcendentals
def D(fr):
    return Decimal(fr.numerator) / Decimal(fr.denominator)

def d_pi():
    getcontext().prec += 2
    lasts, t, s, n, na, d, da = 0, Decimal(3), 3, 1, 0, 0, 24
    while s != lasts:
        lasts = s
        n, na = n + na, na + 8
        d, da = d + da, da + 32
        t = (t * n) / d
        s += t
    getcontext().prec -= 2
    return +s
PI = d_pi()

def d_sincos(x):
    x = x % (2 * PI)
    s, c, term, i = Decimal(0), Decimal(0), Decimal(1), 0
    while True:
        if i % 4 == 0: c += term
        elif i % 4 == 1: s += term
        elif i % 4 == 2: c -= term
        else: s -= term
        i += 1
        term = term * x / i
        if abs(term) < Decimal(10) ** -125:
            return s, c

def d_atan(x):
    if x < 0:
        return -d_atan(-x)
    if x > 1:
        return PI / 2 - d_atan(1 / x)
    for _ in range(4):
        x = x / (1 + (1 + x * x).sqrt())
    s, term, k = Decimal(0), x, 1
    while abs(term) > Decimal(10) ** -125 * abs(x):
        s += term / k
        term = -term * x * x
        k += 2
    return 16 * s

LN2 = Decimal(2).ln()

def truth(name, v):
    x = ext_val(v[16 + 28:16 + 38])
    y = ext_val(v[16 + 38:16 + 48])
    if x is None:
        return None
    X = D(x)
    if name in ('fsin', 'fcos', 'fsincos', 'fptan'):
        s, c = d_sincos(X)
        return {'fsin': {0: s}, 'fcos': {0: c}, 'fsincos': {0: c, 1: s}, 'fptan': {1: s / c}}[name]
    if name == 'f2xm1':
        return {0: (X * LN2).exp() - 1}
    if y is None:
        return None
    Y = D(y)
    if name == 'fpatan':
        if x > 0:
            a = d_atan(Y / X)
        elif x < 0:
            a = d_atan(Y / X) + (PI if y >= 0 else -PI)
        else:
            return None
        return {0: a}
    if name == 'fyl2x':
        return {0: Y * X.ln() / LN2} if x > 0 else None
    if name == 'fyl2xp1':
        return {0: Y * (1 + X).ln() / LN2} if x > -1 else None

def ulps_true(b, tv, trig):
    vb = ext_val(b)
    if vb is None:
        return 1 << 30
    m, se = struct.unpack('<QH', b)
    e = (se & 0x7FFF) or 1
    diff = abs(D(vb) - tv)
    r = diff / D(Fraction(2) ** (e - 16383 - 63))
    if trig:
        r = min(r, diff / D(Fraction(2) ** -64))
    return r

def compare(v, o, tol, swm, name=''):
    ra, rm, reax = o[0:108], o[108:220], o[220:224]
    ea, em, eeax = o[224:332], o[332:444], o[444:448]
    st, steps = struct.unpack_from('<ii', o, 448)
    errs = []
    if st not in (1,):
        errs.append(f'status {st} steps {steps}')
    for off, nm, mask in ((0, 'cw', 0xFFFF), (4, 'sw', swm), (8, 'tw', 0xFFFF)):
        a = struct.unpack_from('<H', ra, off)[0]
        b = struct.unpack_from('<H', ea, off)[0]
        if (a ^ b) & mask:
            errs.append(f'{nm} {a:04x} vs {b:04x}')
    for i in range(8):
        a, b = ra[28 + 10 * i:38 + 10 * i], ea[28 + 10 * i:38 + 10 * i]
        if a != b:
            d = ulps(a, b) if tol else 1 << 30
            if d > tol and tol:                 # the host is not exact either: check the truth
                tv = truth(name, v)
                if tv and i in tv and ulps_true(b, tv[i], name in ('fsin', 'fcos', 'fsincos', 'fptan')) <= 3:
                    continue
            if d > tol:
                errs.append(f'st{i} {a[::-1].hex()} vs {b[::-1].hex()}' + (f' ({float(d):.1f} ulp)' if tol and d < 1 << 30 else ''))
    code = v[:16]
    memlen = 112
    skip = set()
    if code[0] in (0xD9, 0xDD) and code[1] in (0x36, 0x26, 0x34+2):     # FNSTENV / FNSAVE: IP fields
        skip = set(range(12, 28))
    for i in range(memlen):
        if i not in skip and rm[i] != em[i]:
            errs.append(f'mem {rm[:16].hex()} vs {em[:16].hex()}')
            break
    if reax != eeax:
        errs.append(f'eax {reax.hex()} vs {eeax.hex()}')
    return errs

def describe(v):
    code = v[:16].rstrip(b'\xc3').rstrip(b'\x90').hex()
    area = v[16:124]
    cw, sw, tw = struct.unpack_from('<HxxHxxHxx', area)
    regs = ' '.join(area[28 + 10 * i:38 + 10 * i][::-1].hex() for i in range(3))
    return f'code {code} cw {cw:04x} sw {sw:04x} tw {tw:04x} st0-2 {regs} mem {v[124:140].hex()}'

def main():
    flt = sys.argv[1] if len(sys.argv) > 1 else ''
    n = int(sys.argv[2]) if len(sys.argv) > 2 else 200
    names = [k for k in TESTS if flt in k] if flt != '*' else list(TESTS)
    vecs, owners = [], []
    for k in names:
        vs = TESTS[k][0](n)
        vecs += vs
        owners += [k] * len(vs)
    total_bad = {}
    for start in range(0, len(vecs), 20000):
        chunk = vecs[start:start + 20000]
        vb = os.path.join(SCR, 'vectors.bin')
        open(vb, 'wb').write(b''.join(chunk))
        exe = os.path.join(SCR, 'x87test.exe')
        subprocess.run([NASM, '-f', 'bin', '-I', HERE + os.sep, f'-DVECTORS="{vb}"',
                        os.path.join(HERE, 'x87test.asm'), '-o', exe], check=True)
        out = subprocess.run([exe], capture_output=True, check=True).stdout
        assert len(out) == OSZ * len(chunk), (len(out), len(chunk))
        for i, v in enumerate(chunk):
            k = owners[start + i]
            o = out[OSZ * i:OSZ * (i + 1)]
            errs = compare(v, o, TESTS[k][1], TESTS[k][2], k)
            if errs:
                bad = total_bad.setdefault(k, [])
                if len(bad) < int(os.environ.get('X87_SHOW', '3')):
                    bad.append(describe(v) + '\n      ' + '; '.join(errs))
                else:
                    bad.append(None)
    for k in names:
        cnt = owners.count(k)
        bad = total_bad.get(k, [])
        print(f'{k:16} {cnt - len(bad):5}/{cnt}' + ('' if not bad else '  FAIL'))
        for b in bad:
            if b:
                print('    ' + b)

if __name__ == '__main__':
    main()
