import sqlite3
import sys

db, pkg, apk, scopes_file = sys.argv[1:5]
with open(scopes_file, "r", encoding="ascii") as f:
    scopes = [line.strip() for line in f if line.strip()]

con = sqlite3.connect(db)
cur = con.cursor()
cur.execute(
    "INSERT OR REPLACE INTO modules(module_pkg_name, apk_path) VALUES(?,?)",
    (pkg, apk),
)
cur.execute(
    "INSERT OR REPLACE INTO modules_state(module_pkg_name, user_id, enabled, scope_request_blocked) "
    "VALUES(?,?,?,?)",
    (pkg, 0, 1, 0),
)
cur.execute("DELETE FROM scope WHERE module_pkg_name=?", (pkg,))
for s in scopes:
    cur.execute(
        "INSERT OR REPLACE INTO scope(module_pkg_name, app_pkg_name, user_id) VALUES(?,?,?)",
        (pkg, s, 0),
    )
con.commit()
try:
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
except Exception as e:
    print("checkpoint err:", e)
con.commit()
con.close()
print("updated", pkg, "apk", apk, "scopes", len(scopes))
