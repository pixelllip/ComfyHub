import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
for kw in ['泳池', '候车亭', '洗衣']:
    print('=====', kw)
    for r in c.execute("select conversation_id, seq, role, created_at, replace(substr(text,1,120), char(10), ' ') from ai_messages where text like ? order by created_at", ('%' + kw + '%',)):
        print(r)
