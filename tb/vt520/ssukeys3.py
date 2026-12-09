"""+keys file (set 2) -> run520 -k string (set 3, <ms>:<code>, ~ = break)."""
import sys

S3 = {'58': '14', '14': '11'}            # Caps Lock, left Ctrl; keypad and letters keep their code
E0 = {'7C': '57'}                        # Print Screen
out = []
for line in open(sys.argv[1]):
    f = line.split()
    if not f or f[0].startswith('#'):
        continue
    code = S3.get(f[1].upper(), f[1])
    if len(f) > 3:
        if f[1].upper() not in E0:
            sys.exit('ssukeys3: e0 key not mapped: %s' % line.strip())
        code = E0[f[1].upper()]
    out.append('%s:%s%s' % (f[0], '' if f[2] == '1' else '~', code))
print(','.join(out))
