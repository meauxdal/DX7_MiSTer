# Copyright (C) 2026 Elle Ball
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Virtual keyboard via uinput. Usage: vkbd.py "cmd cmd ..."
#   tap:KEY:ms  hold KEY for ms   wait:ms   shot (MiSTer screenshot)
import os, sys, struct, fcntl, time
K = {'F8':66, 'F10':68, 'F1':59, 'HOME':102, 'DEL':111, 'UP':103, 'DOWN':108, 'LEFT':105, 'RIGHT':106, 'PGUP':104, 'PGDN':109, '8':9, 'EQ':13, 'MINUS':12, 'RB':27, 'LB':26}
fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
fcntl.ioctl(fd, 0x40045564, 1)                  # UI_SET_EVBIT EV_KEY
for c in range(1, 120): fcntl.ioctl(fd, 0x40045565, c)
dev = b'vkbd'.ljust(80, b'\0') + struct.pack('<HHHHI', 3, 1, 1, 1, 0) + b'\0' * (4 * 64 * 4)
os.write(fd, dev)
fcntl.ioctl(fd, 0x5501)                          # UI_DEV_CREATE
time.sleep(2)                                    # let Main find it
def ev(t, c, v): os.write(fd, struct.pack('<iiHHi', 0, 0, t, c, v))
def key(c, v): ev(1, c, v); ev(0, 0, 0)
for cmd in sys.argv[1].split():
    p = cmd.split(':')
    if p[0] == 'tap':
        key(K[p[1]], 1); time.sleep(int(p[2]) / 1000); key(K[p[1]], 0)
    elif p[0] == 'wait':
        time.sleep(int(p[1]) / 1000)
    elif p[0] == 'shot':
        open('/dev/MiSTer_cmd', 'w').write('screenshot\n'); time.sleep(1.5)
fcntl.ioctl(fd, 0x5502)
