import sqlite3, json
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
run = '83ad3003-c583-402f-995e-2c00351a7a28'
rows = list(c.execute("select id, type, length(text), replace(substr(text,1,1500), char(10), ' ') from ai_run_events where run_id=? order by rowid", (run,)))
print(len(rows))
for r in rows:
    print(r[0], r[1], r[2])
    print('   ', r[3][:1500])
