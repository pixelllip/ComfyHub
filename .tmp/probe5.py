import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
kw = ['泳池', '洗衣', '候车', '公交', 'pool', 'laundr', 'bus stop', 'fountain', '屋檐', '亭']
for t in ['prompts', 'submit_jobs', 'media_assets', 'ai_conversations', 'ai_messages', 'ai_message_parts', 'ai_runs', 'ai_tool_calls', 'ai_run_events', 'character_cards', 'style_cards', 'workflow_recipes', 'prompts']:
    cn = [r[1] for r in c.execute(f"pragma table_info({t})")]
    hits = {}
    for k in kw:
        cond = ' or '.join([f"cast({x} as text) like '%{k}%'" for x in cn])
        n = c.execute(f"select count(*) from {t} where {cond}").fetchone()[0]
        if n:
            hits[k] = n
    print(t, c.execute(f"select count(*) from {t}").fetchone()[0], hits)
print()
print('=== prompts time range')
print(c.execute("select min(created_at), max(created_at) from prompts").fetchone())
print(c.execute("select min(created_at), max(created_at) from ai_conversations").fetchone())
print(c.execute("select min(created_at), max(created_at) from media_assets").fetchone())
print()
print('=== recent prompts')
for r in c.execute("select id, created_at, substr(title,1,50), substr(positive_prompt,1,110) from prompts order by created_at desc limit 40"):
    print(r)
