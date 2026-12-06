#!/usr/bin/env python3
"""Minimal cpio newc (SVR4) reader/writer -- no external cpio needed.

Used because this machine has no cpio binary and WSL is currently wedged.
Only what the cas initramfs needs: regular files + directories, no devices.
"""
import sys, os, gzip, struct, io

MAGIC = b'070701'
MAGIC_CRC = b'070702'
TRAILER = b'TRAILER!!!'

def _pad4(n):
    return (4 - (n % 4)) % 4

def read_cpio(data):
    """-> list of dict(name, mode, uid, gid, nlink, mtime, data)"""
    out = []
    off = 0
    while off + 110 <= len(data):
        magic = data[off:off+6]
        if magic not in (MAGIC, MAGIC_CRC):
            raise ValueError('bad magic at %d: %r' % (off, magic))
        f = data[off+6:off+110]
        (ino, mode, uid, gid, nlink, mtime, filesize,
         devmaj, devmin, rdevmaj, rdevmin, namesize, chksum) = struct.unpack('<13I', f)
        name = data[off+110:off+110+namesize-1].decode('utf-8', 'replace')
        off += 110 + namesize
        off += _pad4(110 + namesize)
        body = data[off:off+filesize]
        off += filesize
        off += _pad4(filesize)
        if name == 'TRAILER!!!':
            break
        out.append(dict(name=name, mode=mode, uid=uid, gid=gid, nlink=nlink,
                        mtime=mtime, data=body))
    return out

def write_cpio(entries):
    buf = io.BytesIO()
    ino = 1
    for e in entries:
        name = e['name'].encode('utf-8') + b'\0'
        data = e['data']
        hdr = MAGIC + struct.pack('<13I', ino, e['mode'], e['uid'], e['gid'],
                                  e['nlink'], e['mtime'], len(data), 0, 0, 0, 0,
                                  len(name), 0)
        buf.write(hdr); buf.write(name)
        buf.write(b'\0' * _pad4(110 + len(name)))
        buf.write(data)
        buf.write(b'\0' * _pad4(len(data)))
        ino += 1
    name = TRAILER + b'\0'
    hdr = MAGIC + struct.pack('<13I', 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, len(name), 0)
    buf.write(hdr); buf.write(name)
    buf.write(b'\0' * _pad4(110 + len(name)))
    return buf.getvalue()

def main():
    if len(sys.argv) < 4:
        print('usage: cpio_repack.py <base.cpio.gz> <out.cpio.gz> <replace_dir> [add_file:destname ...]')
        sys.exit(2)
    base, out, repdir = sys.argv[1], sys.argv[2], sys.argv[3]
    adds = sys.argv[4:]
    with gzip.open(base, 'rb') as f:
        data = f.read()
    entries = read_cpio(data)
    print('base entries: %d' % len(entries))
    byname = {e['name']: e for e in entries}
    # replace every file present in repdir (flat)
    for e in entries:
        p = os.path.join(repdir, e['name'])
        if os.path.isfile(p) and not os.path.islink(p):
            with open(p, 'rb') as f:
                nd = f.read()
            if nd != e['data']:
                print('  replaced %-32s %d -> %d B' % (e['name'], len(e['data']), len(nd)))
            e['data'] = nd
            e['mode'] = (e['mode'] & 0o777000) | 0o100755
    # add extra files
    for spec in adds:
        src, _, dst = spec.partition(':')
        if not os.path.isfile(src):
            print('  !! missing %s' % src); continue
        with open(src, 'rb') as f:
            nd = f.read()
        if dst in byname:
            byname[dst]['data'] = nd
            print('  updated %-32s %d B' % (dst, len(nd)))
        else:
            entries.append(dict(name=dst, mode=0o100755, uid=0, gid=0, nlink=1,
                                mtime=0, data=nd))
            print('  added   %-32s %d B' % (dst, len(nd)))
    blob = write_cpio(entries)
    with gzip.open(out, 'wb', compresslevel=9) as f:
        f.write(blob)
    print('wrote %s  %d B (cpio %d B)' % (out, os.path.getsize(out), len(blob)))

if __name__ == '__main__':
    main()
