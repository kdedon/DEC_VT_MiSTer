"""Cross-check iss51 cycle/length tables against independent sources and
report opcode coverage of the random suite.

  check_tables.py <mame mcs51ops.cpp> [<out dir with p*.bin and t*.txt>]
"""
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import iss51  # noqa: E402

src = open(sys.argv[1]).read()
m = re.search(r'mcs51_cycles\[256\]\s*=\s*\{([^}]*)\}', src)
mame = [int(x) for x in re.findall(r'\d+', m.group(1))]
assert len(mame) == 256
bad = [o for o in range(256) if o != 0xA5 and mame[o] != iss51.CYC[o]]
print('cycle table vs MAME: %d mismatches %s' % (len(bad), ['%02X' % o for o in bad]))
ok = not bad
if len(sys.argv) > 2:
    seen = set()
    for t in glob.glob(os.path.join(sys.argv[2], 't*.txt')):
        seed = re.search(r't(\d+)\.txt', t).group(1)
        code = open(os.path.join(sys.argv[2], 'p%s.bin' % seed), 'rb').read()
        for line in open(t):
            if line[0] == 'I':
                pc = int(line.split()[2], 16)
                if pc < len(code):
                    seen.add(code[pc])
    missing = [o for o in range(256) if o not in seen]
    print('opcodes executed: %d/256, missing %s' % (len(seen), ' '.join('%02X' % o for o in missing)))
sys.exit(0 if ok else 1)
