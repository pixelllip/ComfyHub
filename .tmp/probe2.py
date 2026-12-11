import sqlite3, json
c = sqlite3.connect('file:.db/comfyhub.db?mode=ro', uri=True)

def cols(t):
    return [r[1] for r in c.execute(f"pragma table_info({t})")]

for t in ['prompts', 'submit_jobs', 'media_assets', 'ai_conversations', 'ai_messages', 'ai_message_parts', 'ai_runs']:
    print(t, cols(t))
    try:
        print('  count', c.execute(f"select count(*) from {t}").fetchone())
    except Exception as e:
        print('  err', e)
print('--- global search')
kw = ['泳池', '洗衣', '候车', '公交', 'pool', 'laundr', 'bus stop', 'bench', 'fountain']
for t in ['prompts', 'submit_jobs', 'media_assets', 'ai_conversations', 'ai_messages', 'ai_message_parts', 'ai_runs', 'ai_tool_calls', 'ai_run_events', 'character_cards', 'style_cards', 'workflow_recipes']:
    cn = cols(t)
    for k in kw:
        cond = ' or '.join([f"cast({x} as text) like '%{k}%'" for x in cn])
        try:
            n = c.execute(f"select count(*) from {t} where {cond}").fetchone()[0]
        except Exception as e:
            n = 'err'
        if n:
            print(t, k, n)
