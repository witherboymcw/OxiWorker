"""Synthetic PNG workload. Runs only inside a new temporary directory."""
from pathlib import Path
from tempfile import TemporaryDirectory
import struct, subprocess,zlib
def chunk(k,d):
    return struct.pack(">I",len(d))+k+d+struct.pack(">I",zlib.crc32(k+d))
with TemporaryDirectory() as t:
    root=Path(t)
    src=root/'frames'
    src.mkdir()
    for i in range(1000):
        (src/f'frame_{i:05}.png').write_bytes(Path('.build/fixtures/frame_6_8.png').read_bytes())
    for w,h in [(1920,1080),(2560,1440),(3840,2160)]:
        row=bytes(range(256))*(w*4//256)
        data=(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+
              chunk(b'IDAT',zlib.compress((b'\0'+row)*h,1))+chunk(b'IEND',b''))
        (src/f'frame_{w}.png').write_bytes(data)
    subprocess.run(['/usr/bin/time','-l','.build/tests','volume',src,root/'state'],check=True)
    assert len(list((src/'oxygen').glob('*.png')))==1003 and len(list(src.iterdir()))==1
    print("PASS 1,003 files including 1080p, 1440p and 4K RGBA")
