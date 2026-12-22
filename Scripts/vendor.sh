#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
rev=e6b47fe4bea553aa4297810f67989d9158555b88
dir=.build/libsmb2-$rev
mkdir -p .build SMB/{include/{apple,smb2},lib}
if [ ! -d "$dir" ]; then
  curl --retry 3 -fsSL "https://codeload.github.com/sahlberg/libsmb2/tar.gz/$rev" | tar -xz -C .build
fi
cp "$dir"/{COPYING,LICENCE-LGPL-2.1.txt} SMB/
cp "$dir"/include/*.h SMB/include/
cp "$dir"/include/apple/config.h SMB/include/apple/
cp "$dir"/include/smb2/*.h SMB/include/smb2/
cp "$dir"/lib/*.{h,c} SMB/lib/
python3 - <<'PY'
from pathlib import Path
p=Path("SMB/lib/libsmb2.c")
import re
# Preserve the last 100 ns digit from the Windows FILETIME wire format.
for header,old,new in [
    ("SMB/include/smb2/smb2.h","long tv_usec;","long tv_usec; long oxi_submicro_ns;"),
    ("SMB/lib/timestamps.c","tv->tv_usec = (smb2_time / 10)", "tv->oxi_submicro_ns = (smb2_time % 10) * 100;\n        tv->tv_usec = (smb2_time / 10)")]:
    target=Path(header)
    source=target.read_text()
    assert source.count(old)==1
    target.write_text("/* OxiWorker, 2026-12-22. Preserve SMB timestamp precision. */\n"+source.replace(old,new))
s,count=re.subn(r"(fs(?:->basic)?\.last_write_time)\.tv_usec \*\s*1000;",r"\1.tv_usec * 1000 + \1.oxi_submicro_ns;",p.read_text())
assert count==3
# Never follow a reparse point while opening an individual file or fetching its stat.
s=s.replace("uint32_t create_options = 0;", "uint32_t create_options = SMB2_FILE_OPEN_REPARSE_POINT;",1)
s=s.replace("cr_req.create_options = 0;", "cr_req.create_options = SMB2_FILE_OPEN_REPARSE_POINT;",1)
a=s.index("smb2_new_name_async(")
b=s.index("smb2_rename_async(",a)
section=s[a:b].replace(" | SMB2_FILE_SHARE_DELETE;", ";").replace("rn_info.replace_if_exist = 0;", "rn_info.replace_if_exist = oxi_replace;")
assert "rn_info.replace_if_exist = oxi_replace;" in section and "SMB2_FILE_SHARE_DELETE" not in section
p.write_text("""/* OxiWorker, 2026-12-22. Exclude competing delete handles during rename.
 * Scope ReplaceIfExists to the synchronous commit call on this thread. */
static _Thread_local int oxi_replace;
""" + s[:a]+section+s[b:]+"""
int oxi_move(struct smb2_context *ctx, const char *from, const char *to, int replace) {
    oxi_replace = replace;
    int result = smb2_rename(ctx, from, to);
    oxi_replace = 0;
    return result;
}
""")
PY
