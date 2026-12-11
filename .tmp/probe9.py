import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
conv = '4a907a10-371e-41bd-9efd-d6895ccbf99c'
print('--- messages')
for r in c.execute("select id, seq, role, status, created_at, model_id, substr(replace(text,char(10),' '),1,160) from ai_messages where conversation_id=? order by seq", (conv,)):
    print(r)
print('--- runs')
for r in c.execute("select id, created_at, status, provider_id, model_id, reasoning_effort, prompt_version, error_code from ai_runs where conversation_id=? order by created_at", (conv,)):
    print(r)
