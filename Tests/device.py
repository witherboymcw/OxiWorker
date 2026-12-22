"""Create an optional transfer fixture for the Debug self-test on a paired iPad."""
import base64, json, pathlib, struct, subprocess, tempfile, zlib
def chunk(k,d):
    return struct.pack(">I",len(d))+k+d+struct.pack(">I",zlib.crc32(k+d))
def encoded(data):
    return base64.b64encode(data).decode('ascii')
samples={}
with tempfile.TemporaryDirectory() as tmp:
    root=pathlib.Path(tmp)
    for w,h in [(1920,1080),(2560,1440),(3840,2160)]:
        row=bytes(range(256))*(w*4//256)
        data=(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+
              chunk(b'IDAT',zlib.compress((b'\0'+row)*h,1))+chunk(b'IEND',b''))
        name=f'frame_{w}.png'
        (root/name).write_bytes(data)
        subprocess.run(['oxipng','-q','-o','max','--strip','all','--dir',str(root/'ref'),str(root/name)],check=True)
        samples[name]=[encoded(data),encoded((root/'ref'/name).read_bytes())]
pathlib.Path(".build/LargeCheck.json").write_text(json.dumps(samples))
