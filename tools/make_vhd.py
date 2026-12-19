"""Create a blank fixed-size VHD with a given CHS geometry (as in an 86Box hdd_NN_parameters line).
usage: python make_vhd.py <out.vhd> <sectors> <heads> <cylinders>"""
import sys, os, struct, uuid, time

out, spt, heads, cyl = sys.argv[1], *map(int, sys.argv[2:5])
assert not os.path.exists(out), 'refusing to overwrite ' + out
size = cyl * heads * spt * 512

f = bytearray(512)
f[0:8] = b'conectix'
struct.pack_into('>I', f, 8, 2)                      # features
struct.pack_into('>I', f, 12, 0x00010000)            # format version
struct.pack_into('>Q', f, 16, 0xFFFFFFFFFFFFFFFF)    # data offset: fixed disk
struct.pack_into('>I', f, 24, int(time.time()) - 946684800)
f[28:32] = b'86bx'
struct.pack_into('>I', f, 32, 0x00010000)
f[36:40] = b'Wi2k'
struct.pack_into('>QQ', f, 40, size, size)
struct.pack_into('>HBB', f, 56, cyl, heads, spt)
struct.pack_into('>I', f, 60, 2)                     # fixed
f[68:84] = uuid.uuid4().bytes
struct.pack_into('>I', f, 64, (~sum(f)) & 0xFFFFFFFF)

with open(out, 'wb') as h:
    h.truncate(size)
    h.seek(size)
    h.write(f)
print(out, size, 'bytes +', len(f))
