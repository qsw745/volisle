"""Temporary fixture variants only. Run after build-ntfs-bridge.sh with cryptography installed."""
import ctypes as C
import errno
import hashlib
import json
import os
import shutil
import struct
import tempfile
from pathlib import Path
from cryptography.hazmat.primitives.ciphers.aead import AESCCM
from ntfs_bridge_test_support import ROOT, LIB, ImageIO, IO

P = C.POINTER(IO)
LIB.nk_bde_open.argtypes = [P, C.c_int, C.c_char_p, C.c_char_p, C.c_size_t]
LIB.nk_bde_open.restype = C.c_void_p
LIB.nk_bde_derive_key.argtypes = [P, C.c_int, C.c_char_p, C.c_char_p, C.c_char_p, C.c_size_t]
LIB.nk_bde_close.argtypes = [C.c_void_p]
LIB.nk_bde_io.argtypes = [C.c_void_p]
LIB.nk_bde_io.restype = IO
base = ROOT / '.workbench/bitlocker-fixtures/xts128'
info = json.loads(base.with_suffix('.json').read_text(encoding='utf-8-sig'))
password = info['password'].encode()
with tempfile.TemporaryDirectory(dir=ROOT / '.workbench') as tmp:
    path = Path(tmp) / 'fixture.img'
    shutil.copyfile(base.with_suffix('.img'), path)
    d = ImageIO(path, readonly=True)
    io = C.byref(d.io)
    key, err = C.create_string_buffer(65), C.create_string_buffer(128)
    assert LIB.nk_bde_derive_key(io, 1, password, key, err, 128) == 0
    offsets = struct.unpack('<3Q', os.pread(d.fd, 24, 176))
    blocks = [os.pread(d.fd, 65536, pos) for pos in offsets]
    def put(copies):
        with path.open('r+b') as f:
            for pos, data in zip(offsets, copies):
                f.seek(pos)
                f.write(data)

    def opened(kind, secret):
        return LIB.nk_bde_open(io, kind, secret, err, 128)

    def transition(state, target):
        return [b[:12] + struct.pack('<HH', state, target) + b[16:] for b in blocks]

    put(transition(5, 1))
    assert not opened(3, key.value), '暂停解密时即便长度未变化也必须停止'
    LIB.nk_bde_access.argtypes = [P]
    access = lambda: LIB.nk_bde_access(io)
    for state, target in ((5, 1), (2, 4), (2, 1), (5, 4)):
        put(transition(state, target))
        assert access() == 3 and not opened(1, password) and C.get_errno() == errno.ENOTSUP
    put([blocks[0], *transition(5, 1)[1:]])
    assert access() in (3, 4) and not opened(3, key.value)
    put(transition(3, 4))
    assert access() == 4 and not opened(3, key.value)
    put(blocks)
    assert access() == 1 and not opened(4, b'')
    print('PASS 暂停、转换中、冲突副本和未知状态均不挂载，普通加密卷不能免密打开')

    # Windows 11 paused decryption on removable NTFS: all three metadata
    # replicas still advertise 4/4 and the full length. The boot layout changed.
    boot = os.pread(d.fd, 512, 0)
    eow = bytes.fromhex('3b4da89280dd0e4d9e4eb1e3284eaed8')
    def set_boot(guid, first, second):
        with path.open('r+b') as f:
            f.seek(160)
            f.write(guid)
            f.seek(200)
            f.write(struct.pack('<QQ', first, second))
    set_boot(eow, 0, 2**64 - 1)
    assert access() == 4 and not opened(3, key.value)
    set_boot(bytes(16), 0, 0)
    assert access() == 4 and not opened(1, password)
    # Reuse unused bytes after the fixture metadata, then restore them.
    desc = offsets[0] + 32768
    saved = os.pread(d.fd, 512, desc)
    with path.open('r+b') as f:
        f.seek(desc)
        f.write(b'FVE-EOW\0' + struct.pack('<HH', 56, 104) + bytes(500))
    for first, second in ((desc, 0), (0, desc)):
        set_boot(eow, first, second)
        assert access() == 3 and not opened(1, password) and not opened(3, key.value) and not opened(4, b'')
        assert LIB.nk_bde_derive_key(io, 1, password, C.create_string_buffer(65), err, 128) != 0
    with path.open('r+b') as f:
        f.write(boot)
        f.seek(desc)
        f.write(saved)
    assert access() == 1 and d.writes == 0
    print('PASS Windows 11 EOW 暂停布局拒绝挂载和导出密钥，损坏描述符与未知布局拒绝访问')

    def datum(role, kind, data):
        return struct.pack('<4H', len(data) + 8, role, kind, 1) + data

    # Construct a new single, unprotected test protector for the disposable copy.
    wrapping, nonce = os.urandom(32), os.urandom(12)
    payload = datum(0, 1, struct.pack('<I', 0x2003) + bytes.fromhex(key.value.decode()))
    sealed = AESCCM(wrapping).encrypt(nonce, payload, None)
    prop = datum(0, 1, struct.pack('<I', 0x2000) + wrapping)
    clear = datum(2, 8, bytes(28) + prop + datum(0, 5, nonce + sealed[-16:] + sealed[:-16]))
    def variant(b, protector):
        entries = bytearray()
        i = 112
        while i < 64 + struct.unpack_from('<I', b, 64)[0]:
            n, role = struct.unpack_from('<HH', b, i)
            assert n >= 8
            if role != 2 or (protector is None and struct.unpack_from('<H', b, i + 34)[0] == 0x800):
                entries.extend(b[i:i+n])
            i += n
        entries.extend(protector or b'')
        return b[:64] + struct.pack('<I', 48 + len(entries)) + b[68:112] + entries
    put([variant(b, None) for b in blocks])
    assert access() == 5 and not opened(4, b'')
    copies = [variant(b, clear) for b in blocks]
    put([copies[0], *blocks[1:]])
    assert access() != 2 and not opened(4, b'')
    put([variant(b, clear[:-1] + bytes([clear[-1] ^ 1])) for b in blocks])
    assert not opened(4, b'')
    put(copies)
    assert access() == 2 and not opened(4, b'bad')
    assert LIB.nk_bde_derive_key(io, 4, b'', key, err, 128) != 0
    d.io.readonly = 0
    assert not opened(4, b'')
    d.io.readonly = 1
    handle = opened(4, b'')
    assert handle, err.value
    view = LIB.nk_bde_io(handle)
    assert view.readonly and not view.pwrite
    vol = LIB.nk_mount_io(C.byref(view), err, 128)
    assert vol, err.value
    for item in info['files']:
        size = item['size']
        buf = C.create_string_buffer(size)
        assert LIB.nk_read(vol, ('/' + item['path']).encode(), 0, size, buf) == size
        assert hashlib.sha256(buf.raw).hexdigest() == item['sha256']
    assert LIB.nk_umount(vol) == 0
    LIB.nk_bde_close(handle)
    assert d.writes == 0
    d.close()
    print('PASS 仅恢复密钥、错误认证、拒绝可写与密钥导出、合成免密卷只读文件校验、零写入')
