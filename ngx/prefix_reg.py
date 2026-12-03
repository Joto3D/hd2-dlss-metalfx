"""Adds or removes the two registry keys DLSS needs in a Wine prefix's system.reg: the root certificate that signed the
bridge core (trusted in that prefix only) and NVIDIA's NGXCore\\FullPath, which tells the game where the core is.

  python3 -I prefix_reg.py on  <system.reg> <root.crt>                 adds the missing ones, prints which (ngx, root)
  python3 -I prefix_reg.py off <system.reg> <root.crt> [ngx] [root]    removes the ones named

Run only while no process uses the prefix: its wineserver rewrites system.reg when it exits. Sections are written in
Wine's own layout and removed exactly, so `off` with what `on` printed leaves the file as `on` found it.
"""
import hashlib, os, ssl, struct, sys, time

NGX_KEY = 'Software\\\\NVIDIA Corporation\\\\Global\\\\NGXCore'
ROOT_KEY = 'Software\\\\Microsoft\\\\SystemCertificates\\\\Root\\\\Certificates\\\\'


def read(path):
    with open(path, 'rb') as f:
        return f.read().decode('latin-1').split('\n')


def write(path, lines):
    tmp = path + '.hd2-dlss.tmp'
    with open(tmp, 'wb') as f:
        f.write('\n'.join(lines).encode('latin-1'))
    os.replace(tmp, path)


def bounds(lines, key):
    start = next((i for i, l in enumerate(lines) if l.lower().startswith('[' + key.lower() + ']')), -1)
    if start < 0:
        return -1, -1
    return start, next((i for i in range(start + 1, len(lines)) if lines[i].startswith('[')), len(lines))


def without(lines, key):
    """Wine ends the file right after its last section, so a last section takes the blank line before it along."""
    start, end = bounds(lines, key)
    if start < 0:
        return lines
    if end < len(lines):
        return lines[:start] + lines[end:]
    if start > 0 and lines[start - 1] == '':
        start -= 1
    return lines[:start] + ['']


def insert(lines, section):
    lines = without(lines, section[0][1:section[0].index(']')])
    while lines and lines[-1] == '':
        lines = lines[:-1]
    return lines + [''] + section + ['']


def filetime(unix):
    return format(unix * 10_000_000 + 116_444_736_000_000_000, 'x')


def root_section(der, unix):
    """crypt32's serialized certificate (property 0x20, reserved 1, DER length, DER), in Wine's 22-then-25 byte lines."""
    blob = ['%02x' % b for b in struct.pack('<III', 0x20, 1, len(der)) + der]
    lines = [f'[{ROOT_KEY}{hashlib.sha1(der).hexdigest().upper()}] {unix}', f'#time={filetime(unix)}']
    at = 0
    while at < len(blob):
        n = min(22 if at == 0 else 25, len(blob) - at)
        text = ','.join(blob[at:at + n])
        at += n
        lines.append(('"Blob"=hex:' if len(lines) == 2 else '  ') + text + (',\\' if at < len(blob) else ''))
    return lines


def main():
    if len(sys.argv) < 4 or sys.argv[1] not in ('on', 'off') or not set(sys.argv[4:]) <= {'ngx', 'root'}:
        sys.exit('usage: prefix_reg.py on <system.reg> <root.crt> | off <system.reg> <root.crt> [ngx] [root]')
    action, reg, crt = sys.argv[1:4]
    der = ssl.PEM_cert_to_DER_cert(open(crt).read())
    keys = {'ngx': NGX_KEY, 'root': ROOT_KEY + hashlib.sha1(der).hexdigest().upper()}
    lines = read(reg)
    if action == 'on':
        unix = int(time.time())
        sections = {'ngx': [f'[{NGX_KEY}] {unix}', f'#time={filetime(unix)}', '"FullPath"="C:\\\\Windows\\\\System32"'],
                    'root': root_section(der, unix)}
        names = [name for name in ('ngx', 'root') if bounds(lines, keys[name])[0] < 0]
        for name in names:
            lines = insert(lines, sections[name])
    else:
        names = sys.argv[4:]
        for name in names:
            lines = without(lines, keys[name])
    if not names:
        return
    write(reg, lines)
    back = read(reg)
    if any((bounds(back, keys[name])[0] >= 0) != (action == 'on') for name in names):
        sys.exit('system.reg did not read back as written: ' + reg)
    print(' '.join(names))


if __name__ == '__main__':
    main()
