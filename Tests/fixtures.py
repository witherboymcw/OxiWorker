import struct,zlib,pathlib,sys,subprocess
folder=pathlib.Path(sys.argv[1])
folder.mkdir(exist_ok=True)
def chunk(name,data):
    return struct.pack(">I",len(data))+name+data+struct.pack(">I",zlib.crc32(name+data))
for color,bits,channels in [(0,1,1),(0,8,1),(2,8,3),(6,8,4),(4,16,2),(6,16,4)]:
    stride=32*channels*bits//8
    raw=b''.join(b'\0'+bytes((i+y)%256 for i in range(stride)) for y in range(20))
    image=(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',32,20,bits,color,0,0,0))+
           chunk(b'tEXt',b'Comment\0'+b'example '*100)+chunk(b'IDAT',zlib.compress(raw,0))+chunk(b'IEND',b''))
    file=folder/f"frame_{color}_{bits}.png"
    file.write_bytes(image)
    subprocess.run(['oxipng','-o','max','--strip','all','--dir',str(folder/'reference'),str(file)],check=True)
sample=folder/'frame_6_8.png'
for level in range(7):
    flags=['--alpha'] if level==3 else ['--zopfli'] if level==4 else []
    subprocess.run(['oxipng','-q','-o',str(level),'--strip','safe',*flags,'--dir',str(folder/f'l{level}'),str(sample)],check=True)
