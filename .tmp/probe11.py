import sqlite3, json
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
run = '83ad3003-c583-402f-995e-2c00351a7a28'
rows = list(c.execute("select * from ai_tool_calls where run_id=? order by rowid", (run,)))
cn = [d[0] for d in c.execute("select * from ai_tool_calls limit 1").description]
print(cn)
for r in rows:
    d = dict(zip(cn, r))
    print({k: (str(v)[:300]) for k, v in d.items() if v not in (None, '')})
    print('-'*60)
