import sqlite3, re, json, datetime
c = sqlite3.connect('file:.db/comfyhub.db?mode=ro', uri=True)

def search(sql, params=()):
    return list(c.execute(sql, params))

print('=== latest prompts')
for r in search("select id, created_at, title, substr(positive_prompt,1,120) from prompts order by created_at desc limit 30"):
    print(r)

print()
print('=== ai_conversations (recent)')
for r in search("select id, created_at, updated_at, title, model_id from ai_conversations order by created_at desc limit 15"):
    print(r)

print()
print('=== ai_runs with skills, recent')
for r in search("select id, conversation_id, created_at, model_id, substr(skill_snapshot,1,200) from ai_runs order by created_at desc limit 15"):
    print(r)
