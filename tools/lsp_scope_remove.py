import sqlite3
import sys

db = sys.argv[1]
remove = sys.argv[2:]
con = sqlite3.connect(db)
cur = con.cursor()
if remove:
    marks = ",".join("?" for _ in remove)
    cur.execute(
        "DELETE FROM scope WHERE module_pkg_name='com.vcam.lsposed' AND app_pkg_name IN (%s)"
        % marks,
        remove,
    )
con.commit()
try:
    cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")
except Exception as e:
    print("checkpoint err:", e)
con.commit()
print(
    "scope rows:",
    cur.execute(
        "select count(*) from scope where module_pkg_name='com.vcam.lsposed'"
    ).fetchone()[0],
)
con.close()
