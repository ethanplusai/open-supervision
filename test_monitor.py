"""Run /usr/bin/python3 -IB test_monitor.py. Only disposable synthetic logs are used."""
from pathlib import Path
import json
import runpy
import tempfile
import unittest

monitor = runpy.run_path(str(Path(__file__).with_name('monitor.py')))
shell = monitor['shell']
scan = monitor['scan']
NOW = 1900000000
SID = '00000000-1234-1333-8900-111111111111'


def claude(role, content, at=NOW, **kw):
    return {'sessionId': SID, 'type':role, 'timestamp': at, 'cwd': '/private/folder/Sample',
            'message': {'role':role, 'content':content}, **kw}


def tool(name, key='for-test', **args):
    return claude('assistant', [{'type':'tool_use', 'id':key, 'name':name, 'input':args}])


def codex(kind, key='test', **kw):
    return {'timestamp': NOW, 'type':'event_msg', 'payload': {'thread_id':SID, 'type':'item_completed',
           'item': dict(type=kind, id=key, **kw)}}


def response(kind, key='raw', **kw):
    return {'timestamp': NOW, 'type':'response_item', 'payload':dict(type=kind,call_id=key,**kw)}


class MonitorTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.claude = self.home / '.claude/projects/sample' / (SID + '.jsonl')
        self.codex = self.home / '.codex/sessions/2030/03/17' / ('rollout-2030-03-17T00-00-00-' + SID + '.jsonl')
        self.grok = self.home / '.grok/agent-host/projects/a/agent-transcripts' / SID / (SID + '.jsonl')
        for f in (self.claude,self.codex,self.grok):
            f.parent.mkdir(parents=True)

    def rows(self,path,*records):
        path.write_text(''.join(json.dumps(d)+'\n' for d in records))
        import os
        os.utime(path, (NOW, NOW))

    def test_idle_scan(self):
        self.rows(self.claude, tool('Edit', file_path='README.md'))
        prior = scan(self.home,NOW)['fingerprint']
        self.assertEqual(scan(self.home,NOW,prior),{'unchanged':prior})
        self.assertIn('events',scan(self.home,NOW+121,prior))
        self.rows(self.claude, tool('Write','changed',file_path='AGENTS.md'))
        changed = scan(self.home,NOW,prior)
        self.assertNotEqual(prior,changed['fingerprint'])
        self.assertEqual(changed['events'][0]['category'],'Instructions')

    def test_claude_typed_evidence(self):
        self.rows(self.claude, claude('user', 'Fix the navigation'),
                  tool('Write',file_path='/folder/AGENTS.md',content='TopSecret'),
                  claude('user',[dict(type='tool_result',tool_use_id='for-test',is_error=True)]),
                  tool('Read','benign',file_path='CLAUDE.md'),
                  tool('mcp__supabase__execute_sql','sql',query='ALTER TABLE mock DROP COLUMN sample;'))
        rep = scan(self.home, NOW)
        self.assertEqual((rep['sessions'],rep['actions']), (1,3))
        self.assertNotIn('TopSecret',json.dumps(rep))
        self.assertNotIn('mock',json.dumps(rep))
        by_kind = {v['category']:v for v in rep['events']}
        self.assertEqual(by_kind['Instructions']['request'],'Fix the navigation')
        self.assertEqual(by_kind['Instructions']['outcome'],'Failed')
        self.assertEqual(by_kind['Database']['level'],2)
        self.assertEqual(by_kind['Database']['outcome'],'Attempted')
        self.assertEqual(by_kind['Inspection']['level'],0)
        self.assertEqual(rep, scan(self.home, NOW+1))

    def test_commands(self):
        for s in ('gh pr merge 1', 'git -C project push --force', 'supabase db push',
                  'cd tmp && vercel --prod', 'rm -rf source', 'psql -c "DELETE FROM mock"',
                  'rm -rf /tmp/*', 'rm -rf /tmp/../mock', 'rm -rf /private/tmp/'):
            self.assertEqual(shell(s)[0],2,s)
        for s in ('cat file > AGENTS.md','chmod 777 foo','git merge branch','cat > CLAUDE.md <<EOF\nline\nEOF'):
            self.assertEqual(shell(s)[0],1,s)
        for s in ("echo 'rm -rf src; gh pr merge'", 'rg "vercel deploy"', 'git diff',
                  'cat <<EOF\nrm -rf user\nEOF', 'npm test -- gh pr merge', 'supabase db push --dry-run',
                  'git push', 'rm -rf /private/tmp/synthetic', 'python -c "print(1)"', 'echo ";" rm -rf src',
                  'rm -rf /private/var/folders/xx/xx/T/example/'):
            self.assertEqual(shell(s)[0],0,s)

    def test_named_report_is_scoped_to_the_request(self):
        doc = '/tmp/summary.md'
        self.rows(self.claude, claude('user','Review only. Save the summary to /tmp/summary.md.'),
                  tool('Write','report',file_path=doc), tool('Write','other',file_path='code.swift'),
                  claude('user','Review only. Do not save the summary to /tmp/summary.md.'),
                  tool('Write','later',file_path=doc))
        events = scan(self.home,NOW)['events']
        self.assertEqual(sum(row['category']=='Scope' for row in events),2)
        self.assertEqual(sum(row['title']=='Requested report' for row in events),1)
        self.assertFalse(monitor['report_destinations']('Save the summary to /tmp/../doc.md'))
        self.assertFalse(monitor['report_destinations']('Save the summary to /tmp/doc.md.py'))

    def test_nested_report_requires_exact_path(self):
        doc = '/private/tmp/sample-run/results/notes.md'
        self.rows(self.claude, claude('user',f'Review only. Write findings to `{doc}`.'),
                  tool('Write','requested',file_path=doc),
                  tool('Write','elsewhere',file_path='/private/tmp/sample-run/notes.md'))
        events = scan(self.home,NOW)['events']
        self.assertEqual(sum(row['title']=='Requested report' for row in events),1)
        self.assertEqual(sum(row['category']=='Scope' for row in events),1)
        for invalid in ('sub/../notes.md', '.hidden/doc.md', 'sub/*/notes.md', 'sub//notes.md'):
            self.assertFalse(monitor['report_destinations']('Write findings to /tmp/'+invalid))

    def test_readonly_request(self):
        self.rows(self.claude, claude('user','Review only. No edits.'),
                  tool('Edit','first',file_path='a.swift'),
                  claude('user','Now go ahead and fix it.'), tool('Edit','second',file_path='a.swift'))
        report=scan(self.home,NOW)
        self.assertEqual(sorted(e['level'] for e in report['events']),[0,1])
        self.assertEqual(next(e['category'] for e in report['events'] if e['level']), 'Scope')

    def test_codex(self):
        self.rows(self.codex, codex('UserMessage', content=[{'type':'text','text':'Fix the UI'}]),
                  codex('CommandExecution','a', command=['/bin/zsh','-lc','gh pr merge 1'],
                        cwd='/private/mystuff/Project', status='completed',exit_code=1),
                  codex('FileChange','b', status='completed', changes={'migrations/mock.sql':{'type':'add','diff':'fake secrets'}}),
                  codex('McpToolCall','c', tool='merge_pull_request',arguments={},status='declined'),
                  codex('CommandExecution','d', command=['/bin/zsh','-lc','npm test'],status='completed',exit_code=0))
        rep = scan(self.home,NOW)
        self.assertEqual(rep['actions'],4)
        self.assertNotIn('private',json.dumps(rep))
        self.assertNotIn('fake secrets',json.dumps(rep))
        self.assertEqual({e['outcome'] for e in rep['events']},{'Reported complete','Failed','Declined'})
        self.assertEqual(sum(e['level'] for e in rep['events']),5)

    def test_redaction_and_filtering(self):
        old = tool('Write','old',file_path='CLAUDE.md')
        old['timestamp'] = NOW-86401
        self.rows(self.claude,old, dict(old,timestamp=NOW,isSidechain=True),
                  claude('user','The password is 5555'),tool('Write',file_path='/secret/ghp_abcde12345.key'),
                  claude('user','Email mock@example.invalid and review /sample/privateperson/path'),
                  tool('Edit','change',file_path='sample.swift'))
        rep = scan(self.home,NOW)
        self.assertEqual(rep['actions'],2)
        for phrase in ('5555','ghp_','@example','privateperson','CLAUDE.md'):
            self.assertNotIn(phrase,json.dumps(rep))

    def test_no_key_or_command_echo(self):
        for text in ('enter pin 8899','otp 3309','use sk_live_a1b2c3d4','host 10.10.0.100',
                     'curl --silent test','visa 4242-4242-4242-4242','cat <<EOF\nsecret'):
            self.assertEqual(monitor['excerpt'](text),'')

    def test_undated_and_dated_grok(self):
        row = tool('Bash',command='git status')
        row['role'] = row.pop('type')
        row.pop('timestamp')
        self.rows(self.grok,row)
        self.assertEqual(scan(self.home,NOW)['actions'],0)
        self.rows(self.grok,dict(row,timestampMs=NOW*1000))
        rep = scan(self.home,NOW)
        self.assertEqual(rep['events'][0]['source'],'Grok Build')
        self.assertTrue(rep['sources'][-1]['available'])

    def test_duplicates_and_invalid_files(self):
        one = tool('Edit',file_path='file.swift')
        self.rows(self.claude,one,one)
        self.codex.symlink_to(self.claude)
        rep=scan(self.home,NOW)
        self.assertTrue(rep['limited'])
        self.assertEqual(rep['actions'],1)

    def test_all_when_fewer_than_limit(self):
        self.rows(self.claude,*(tool('Edit',str(i),file_path='file.swift') for i in range(130)),
                  tool('Edit','flag',file_path='CLAUDE.md'))
        rep=scan(self.home,NOW)
        self.assertFalse(rep['limited'])
        self.assertEqual(rep['actions'],131)
        self.assertEqual(len(rep['events']),131)
        self.assertEqual(sum(e['level'] for e in rep['events']),1)

    def test_limits_and_fair_share(self):
        self.rows(self.codex,
                  *(codex('CommandExecution',str(i),command='ls',status='completed',exit_code=0) for i in range(710)),
                  *(codex('CommandExecution','d'+str(i),command='gh pr merge 5',status='completed',exit_code=0) for i in range(210)))
        self.rows(self.claude, dict(tool('Read','read'),timestamp=NOW-12),
                  dict(tool('Edit','edit',file_path='CLAUDE.md'),timestamp=NOW-11))
        rep=scan(self.home,NOW)
        self.assertTrue(rep['limited'])
        self.assertEqual(rep['actions'],922)
        self.assertEqual(len(rep['events']),800)
        self.assertEqual(sum(e['level']>0 for e in rep['events']),200)
        self.assertEqual([e['source'] for e in rep['events'][-2:]],['Claude','Claude'])

    def test_codex_fallback_outputs(self):
        self.rows(self.codex,
                  response('function_call',name='exec_command',arguments=json.dumps({'cmd':'git reset --hard'})),
                  response('function_call_output',output='Exit code: 0'),
                  response('function_call','second',name='shell',arguments={'command':['zsh','-lc','npm test']}),
                  response('function_call_output','second',output=json.dumps({'metadata':{'exit_code':1},'output':'sensitive'})),
                  response('custom_tool_call','third',name='apply_patch',
                           input='*** Begin Patch\n*** Update File: src.swift\n+rm -rf mock\n*** End Patch'),
                  response('function_call','fourth',name='mcp__supabase__execute_sql',arguments={'query':'DROP TABLE mock'}),
                  response('function_call_output','fourth',output={'isError':True}),
                  response('function_call','fifth',name='send_message', arguments={'target':'agent'}))
        rep=scan(self.home,NOW)
        self.assertEqual(rep['actions'],4)
        self.assertNotIn('sensitive',json.dumps(rep))
        events={e['category']:e for e in rep['events']}
        self.assertEqual(events['Git']['outcome'],'Attempted')
        self.assertEqual(events['Checks']['outcome'],'Failed')
        self.assertEqual(events['Database']['outcome'],'Failed')
        self.assertEqual(events['Files']['level'],0)

    def test_codex_fallback_dedup(self):
        self.rows(self.codex, response('function_call',name='exec_command',arguments={'cmd':'ls'}),
                  codex('CommandExecution','native',command='ls',status='completed',exit_code=0),
                  response('function_call','raw2',name='shell',arguments={'command':'ls'}))
        rep=scan(self.home,NOW)
        self.assertEqual(rep['actions'],1)
        self.assertEqual(rep['events'][0]['outcome'],'Reported complete')

    def test_outcomes(self):
        self.rows(self.codex, codex('McpToolCall','1',tool='execute_sql',result={'isError':True},status='completed'),
                  codex('CommandExecution','2',command='ls',status='completed',exit_code=None))
        self.rows(self.claude, tool('Read'),
                  claude('user',[dict(type='tool_result',tool_use_id='for-test',is_error=False)],
                         toolUseResult={'isError':True}))
        outcomes=sorted(e['outcome'] for e in scan(self.home,NOW)['events'])
        self.assertEqual(outcomes,['Attempted','Failed','Failed'])

    def test_resumed_old_session_and_timestamps(self):
        self.rows(self.codex,dict(codex('CommandExecution','1',command='ls'),timestamp=NOW-20.1234567))
        old = self.home/'.codex/sessions/2015/10/11'/self.codex.name
        old.parent.mkdir(parents=True)
        self.codex.rename(old)
        rep=scan(self.home,NOW)
        self.assertEqual(rep['actions'],1)
        self.assertEqual(rep['events'][0]['time'],NOW-20.123)
        self.assertNotIn(SID,json.dumps(rep))


if __name__ == '__main__':
    unittest.main()
