"""Rewrite a .tar.gz so that every symlink and hard link is stored as a copy of
the file it points to.

Windows' tar.exe can only create symlinks with admin rights or Developer Mode,
so a Windows bundle containing any fails to extract for normal users. A few
artifacts ship links (Bzip2_jll's bin/, for example).

Usage: python dereference-links.py IN.tar.gz OUT.tar.gz
"""
import posixpath
import sys
import tarfile


def link_target(members, member):
    """The regular file `member` resolves to, following chains of links."""
    seen = set()
    while member.issym() or member.islnk():
        if member.name in seen:
            raise ValueError(f"link cycle at {member.name}")
        seen.add(member.name)
        if member.islnk():
            name = member.linkname
        elif member.linkname.startswith("/"):
            raise ValueError(f"{member.name}: absolute symlink to {member.linkname}")
        else:
            name = posixpath.normpath(
                posixpath.join(posixpath.dirname(member.name), member.linkname))
        member = members[name]
    if not member.isfile():
        raise ValueError(f"{member.name}: links to a directory or special file")
    return member


def dereference(src, dst):
    # Level 6 like gzip's default; tarfile's default 9 takes twice as long.
    with tarfile.open(src, "r:gz") as tin, \
            tarfile.open(dst, "w:gz", compresslevel=6) as tout:
        entries = tin.getmembers()
        members = {m.name: m for m in entries}
        copied = 0
        for m in entries:
            if m.issym() or m.islnk():
                target = link_target(members, m)
                copy = tarfile.TarInfo(m.name)
                copy.size, copy.mode, copy.mtime = target.size, target.mode, target.mtime
                tout.addfile(copy, tin.extractfile(target))
                copied += 1
            else:
                tout.addfile(m, tin.extractfile(m) if m.isfile() else None)
    print(f"{dst}: {len(entries)} entries, {copied} links replaced by copies")


if __name__ == "__main__":
    dereference(sys.argv[1], sys.argv[2])
