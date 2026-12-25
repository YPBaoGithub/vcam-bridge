import sqlite3
import sys

db = sys.argv[1]
con = sqlite3.connect(db)
cur = con.cursor()
tables = [r[0] for r in cur.execute("select name from sqlite_master where type='table'")]
print("tables:", tables)
for t in tables:
    sql = cur.execute("select sql from sqlite_master where name=?", (t,)).fetchone()[0]
    print("== schema", t)
    print(sql)
    rows = list(cur.execute("select * from " + t + " limit 30"))
    for r in rows:
        print("  ", r)
con.close()
