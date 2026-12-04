"""New chat → Choose a folder lists real folders, searches a few levels down, opens typed paths (issue #21).
Run: python tools/test_folders.py   (CI: Linux, macOS, Windows)"""
import os, sys, tempfile

sys.argv = ["x", "7789"]
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import server  # noqa: E402

root = os.path.realpath(tempfile.mkdtemp())
for d in ("alpha/src", "alpha/node_modules/src-skip", "beta", ".hidden", "Gamma Space"):
    os.makedirs(os.path.join(root, d))
open(os.path.join(root, "file.txt"), "w").close()

r = server.browse_folders(root)
names = [d["name"] for d in r["dirs"]]
assert names == ["alpha", "beta", "Gamma Space"], names       # folders only, sorted, no hidden ones
assert os.path.realpath(os.path.expanduser(r["parent"])) == os.path.dirname(root)
assert [d["name"] for d in server.browse_folders(root, "gam")["dirs"]] == ["Gamma Space"]
deep = server.browse_folders(root, "src")["deeper"]
assert [os.path.basename(d["path"]) for d in deep] == ["src"], deep   # alpha/src found, node_modules skipped
assert [d["name"] for d in server.browse_folders(root, ".hid")["dirs"]] == [".hidden"]
typed = server.browse_folders("", os.path.join(root, "alp"))       # a partial typed path
assert [d["name"] for d in typed["dirs"]] == ["alpha"], typed
assert server.browse_folders("", os.path.join(root, "beta"))["abs"] == os.path.join(root, "beta")
assert server.browse_folders(os.path.join(root, "nope"))["abs"] == os.path.realpath(server.HOME)
if os.name == "nt":
    assert server.browse_folders()["roots"], "drives listed on Windows"
print("folder browser: ok")
