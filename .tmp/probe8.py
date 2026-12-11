import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
mid = '6b56127d-8179-4fb6-a3c9-54d1a5a8a253'
m = c.execute("select conversation_id, seq, role, created_at, provider_id, model_id from ai_messages where id=?", (mid,)).fetchone()
print(m)
conv = m[0]
print('--- conversation')
print(c.execute("select id, title, created_at, updated_at from ai_conversations where id=?", (conv,)).fetchone())
print('--- full text')
t = c.execute("select text from ai_message_parts where message_id=? and ordinal=8", (mid,)).fetchone()
print(t[0])
