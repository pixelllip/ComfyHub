import sqlite3, sys
sys.stdout.reconfigure(encoding='utf-8')
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
r = c.execute("select seq, text from ai_messages where conversation_id='46fb8ae6-5637-40b5-9bc0-a213f2d40dc5' and seq=2").fetchone()
print(r[1][:1500])
print('...')
i = r[1].find('候车亭')
print(r[1][max(0, i-600):i+900])
