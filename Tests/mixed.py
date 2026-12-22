"""Only called via Scripts/loopback.sh with a newly created temporary share."""
import os,subprocess,time
from pathlib import Path
source=Path(os.environ['TEST_SHARE'])
assert source.is_dir() and not list(source.iterdir())
png=Path('.build/fixtures/frame_6_8.png').read_bytes()
expected=Path('.build/fixtures/reference/frame_6_8.png').read_bytes()
names=[f"frame_{i:03d}.png" for i in range(45)]
for n in names:(source/n).write_bytes(png)
remote=subprocess.Popen(['.build/tests','mixed'],stdout=subprocess.PIPE,text=True)
deadline=time.monotonic()+20
while not list(source.glob("poxi_*/*.png")):
    assert time.monotonic()<deadline
    time.sleep(0.01)
local=subprocess.Popen(['zsh','-c','source ./persistentoxipng.zsh; poxi "$1"','poxi',source],stdout=subprocess.PIPE,text=True)
a=remote.communicate(timeout=100)[0]
b=local.communicate(timeout=100)[0]
print(a,b)
assert remote.returncode==local.returncode==0
count=int(a.split('completed ')[-1].split()[0])
assert 0<count<len(names) and count+int(b.split('Files compressed: ')[1].split('/')[0])==len(names)
assert {p.name for p in source.iterdir()}=={'oxygen'}
assert sorted(p.name for p in (source/'oxygen').iterdir())==names
assert all((source/'oxygen'/n).read_bytes()==expected for n in names)
print("PASS SMB2 and unmodified local POSIX worker on same share")
