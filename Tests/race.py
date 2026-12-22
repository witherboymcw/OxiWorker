from tempfile import TemporaryDirectory
from pathlib import Path
import subprocess,time,shutil,concurrent.futures
cli=".build/tests"
png=Path(".build/fixtures/frame_6_8.png").read_bytes()
expected=Path(".build/fixtures/reference/frame_6_8.png").read_bytes()
with TemporaryDirectory() as tmp:
    base=Path(tmp)
    src=base/"test 空"
    src.mkdir()
    (src/"frame_1.png").write_bytes(png)
    state=base/"resume"
    assert subprocess.run([cli,"kill",src,state]).returncode==73
    assert len(list(src.glob("poxi_*/frame_1.png")))==1
    subprocess.run([cli,"resume",src,state],check=True)
    assert (src/"oxygen/frame_1.png").read_bytes()==expected
    print("PASS process exit after rename and relaunch",flush=True)
    src=base/"race"
    src.mkdir()
    names={f"frame_空 {i:03d}.png" for i in range(160)}
    for name in names:(src/name).write_bytes(png)
    empty=base/"empty"
    empty.mkdir()
    start=time.monotonic()
    commands=[["zsh","-c",'source ./persistentoxipng.zsh; poxi "$1"',"poxi",src]]
    commands+=[[cli,"race",src,base/str(i)] for i in range(3)]
    commands+=[[cli,"race",empty,base/"idle"]]
    processes=[subprocess.Popen(c,stdout=subprocess.PIPE,text=True) for c in commands]
    results=[p.communicate(timeout=110)[0] for p in processes]
    print(results)
    assert all(p.returncode==0 for p in processes)
    assert time.monotonic()-start>=30 and not list((empty/"oxygen").iterdir())
    count=int(results[0].split("Files compressed: ")[1].split("/")[0])+sum(int(x.split()[1]) for x in results[1:])
    assert count==len(names) and {x.name for x in src.iterdir()}=={"oxygen"}
    assert {x.name for x in (src/"oxygen").iterdir()}==names
    assert all(x.read_bytes()==expected for x in (src/"oxygen").iterdir())
    print("PASS unmodified poxi + 3 Swift workers, 160 unique outputs, empty source and 30s wait")
