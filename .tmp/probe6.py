import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
for r in c.execute("select id, created_at, title, positive_prompt from prompts where positive_prompt like '%洗衣%' or positive_prompt like '%泳池%' or positive_prompt like '%bus stop%' or positive_prompt like '%laundr%' order by created_at"):
    print(r[0], r[1], r[2])
    print(r[3][:800].replace('\n', ' | '))
    print('-'*80)
