import sqlite3
import sys

db = sys.argv[1]
pkg = sys.argv[2] if len(sys.argv) > 2 else "com.vcam.lsposed"
c = sqlite3.connect(db)
print("module row:", list(c.execute("select * from modules where module_pkg_name=?", (pkg,))))
print("state:", list(c.execute("select * from modules_state where module_pkg_name=?", (pkg,))))
n = c.execute("select count(*) from scope where module_pkg_name=?", (pkg,)).fetchone()[0]
print("scope count:", n)
print("camera pkgs in scope:", list(c.execute(
    "select app_pkg_name from scope where module_pkg_name=? and app_pkg_name like '%camera%'", (pkg,))))
print("vcam.test in scope:", list(c.execute(
    "select app_pkg_name from scope where module_pkg_name=? and app_pkg_name='com.vcam.test'", (pkg,))))
print("other modules:", list(c.execute(
    "select module_pkg_name,enabled from modules_state")))
c.close()
