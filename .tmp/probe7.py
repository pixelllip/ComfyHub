import sqlite3, re
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)

def conv_of(msg):
    return c.execute("select conversation_id from ai_messages where id=?", (msg,)).fetchone()

rows = list(c.execute("select message_id, ordinal, substr(text,1,400) from ai_message_parts where type='text' and text like '%泳池%' or (type='text' and text like '%候车%') order by message_id, ordinal"))
for r in rows:
    print(r[0], r[1], r[2].replace('\n', ' | ')[:400])
    print('-'*60)
