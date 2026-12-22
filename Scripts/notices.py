import json,subprocess,pathlib,re
P=pathlib.Path
with open("ThirdParty.txt","w") as out:
    def include(path):
        print(path.read_text(errors="replace"),file=out)
    print("OxiWorker • Third-party notices\n\nSMBTransport dynamically links the vendored libsmb2 sources.\nhttps://github.com/sahlberg/libsmb2\nOxiWorker modifies the rename operation as documented in Scripts/vendor.sh.\n",file=out)
    include(P("SMB/COPYING"))
    include(P("SMB/LICENCE-LGPL-2.1.txt"))
    headers=set()
    for file in sorted(P('SMB').rglob('*')):
        if file.suffix not in ['.c','.h']:continue
        for comment in re.findall(r'/\*.*?\*/',file.read_text(errors='replace'),re.S):
            if re.search('copyright|permission is hereby|redistribution and use',comment,re.I):headers.add(comment)
    print('\n'.join(sorted(headers)),file=out)
    pkgs=json.loads(subprocess.check_output(['cargo','metadata','--format-version','1','--locked','--manifest-path','Native/Cargo.toml']))['packages']
    for p in pkgs:
        if not p['source']:continue
        print('\n',p['name'],p['version'],p['license'],p['repository'],file=out)
        root=P(p['manifest_path']).parent
        for f in sorted(root.rglob('*')):
            if f.is_file() and f.name.lower().startswith(('licen','copying','notice')):include(f)
    sysroot=P(subprocess.check_output(['rustc','--print','sysroot'],text=True).strip())
    for f in sorted((sysroot/'share/doc/rust/licenses').glob('*')):
        if f.is_file():include(f)
