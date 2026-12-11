import sqlite3, sys
sys.stdout.reconfigure(encoding='utf-8')
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
run = '83ad3003-c583-402f-995e-2c00351a7a28'
for r in c.execute("select seq, event_type, length(payload_json) from ai_run_events where run_id=? and event_type not like 'text.delta' and event_type not like 'reasoning.delta' order by seq", (run,)):
    print(r)
