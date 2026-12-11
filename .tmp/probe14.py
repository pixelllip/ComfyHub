import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
run = '83ad3003-c583-402f-995e-2c00351a7a28'
rows = list(c.execute("select seq, event_type, payload_json from ai_run_events where run_id=? and event_type in ('reasoning.delta') order by seq", (run,)))
print('reasoning deltas:', len(rows))
txt = ''.join(__import__('json').loads(r[2]).get('text', '') for r in rows)
import re
for kw in ['泳池', '洗衣', '候车', '题材', '场景', '预设', '技能', 'skill', '记忆', 'recall', '说明为什么', '选']:
    print(kw, txt.count(kw))
print('LEN', len(txt))
open('.tmp/run1_reasoning.txt', 'w', encoding='utf-8').write(txt)
