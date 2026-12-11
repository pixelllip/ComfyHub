import sqlite3
c = sqlite3.connect('file:.db/comfyhub.db?mode=ro', uri=True)

print('=== prompts with pool/fountain/bench')
for r in c.execute("select id, created_at, substr(title,1,40), substr(positive_prompt,1,160) from prompts where lower(positive_prompt) like '%pool%' or lower(positive_prompt) like '%fountain%' or lower(positive_prompt) like '%bench%' or positive_prompt like '%泳池%' order by created_at"):
    print(r)

print()
print('=== submit_jobs')
for r in c.execute("select queue_id, conversation_id, run_id, state, ok, created_at, substr(payload_json,1,300) from submit_jobs order by created_at"):
    print(r)
