import sqlite3
c = sqlite3.connect('file:.tmp/live.db?mode=ro', uri=True)
mid = '5f8ef14e-2a1a-43f1-b06e-a269ea00ac7c'
for r in c.execute("select ordinal, type, attachment_id, tool_call_id, length(text), substr(replace(text,char(10),' '),1,300), substr(json_payload,1,200) from ai_message_parts where message_id=? order by ordinal", (mid,)):
    print(r)
    print('-'*60)
