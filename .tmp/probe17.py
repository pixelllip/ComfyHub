import sqlite3, sys
sys.stdout.reconfigure(encoding='utf-8')
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
print('--- tool call counts by name (top 40)')
for r in c.execute("select name, count(*) from ai_tool_calls group by name order by 2 desc limit 40"):
    print(r)
print()
print('--- history / search related calls')
for r in c.execute("""select run_id, name, substr(arguments_json,1,200), created_at from ai_tool_calls
 where name like '%recall%' or name like '%search%' or name like '%history%' or name like '%conversation%' or name like '%recent%'
 order by created_at desc limit 30"""):
    print(r)
