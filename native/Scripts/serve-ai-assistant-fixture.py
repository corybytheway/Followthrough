#!/usr/bin/env python3
# Created by Cory McCabe
"""Shared synthetic loopback workspace for AI-assistant preference UI checks."""
import argparse
import copy
import json
import threading
import time
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse
from zoneinfo import ZoneInfo


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=4537)
    parser.add_argument('--directory', type=Path, default=Path('/private/tmp/ft-ai-assistant-fixture'))
    parser.add_argument('--default-assistant', choices=['chatgpt', 'claude', 'gemini', 'gemini_ai_studio', 'grok', 'perplexity', 'copilot'])
    args = parser.parse_args()
    origin = f'http://127.0.0.1:{args.port}'
    args.directory.mkdir(parents=True, exist_ok=True)
    now = datetime.now(ZoneInfo('America/Chicago'))
    stamp = now.isoformat()
    session = {'accessToken': 'fictional-assistant-ui-token', 'refreshToken': 'fictional-assistant-refresh',
               'expiresAt': (time.time() + 86400) * 1000, 'ownerId': 'assistant-ui-fixture', 'sessionId': 'assistant-ui-fixture'}
    workspace = {
        'version': 1, 'revision': 1, 'supportsChangeWait': True,
        'projects': [{'id': 'assistant-project', 'name': 'Synthetic Studio', 'shortName': 'QA',
                      'aliases': ['Synthetic Studio'], 'description': 'Fictional assistant routing checks only.', 'color': '#7652DB'}],
        'tasks': [{'id': 'assistant-routing-draft', 'title': 'Preview assistant routing only', 'projectId': 'assistant-project',
                   'notes': 'Leave the assistant draft unsent. Do not perform any work or call the completion URL.',
                   'source': 'Synthetic UI fixture. No user data, connected services, or real work.',
                   'steps': [{'id': 'done-step', 'title': 'Preserve this completed step', 'done': True},
                             {'id': 'preview-step', 'title': 'Inspect the unsent draft', 'done': False}],
                   'estimateMinutes': 15, 'remainingMinutes': 15, 'priority': 'medium', 'status': 'ready',
                   'blockers': [], 'splittable': False, 'createdAt': stamp, 'updatedAt': stamp,
                   'dueDate': None, 'notBefore': None, 'completedAt': None}],
        'blocks': [{'id': 'assistant-block', 'taskId': 'assistant-routing-draft', 'start': stamp,
                    'end': (now + timedelta(minutes=30)).isoformat()}],
        'busy': [], 'warnings': [], 'recentRequests': [], 'plannedAt': stamp, 'currentDate': now.date().isoformat(),
        'settings': {'timeZone': 'America/Chicago', 'workStart': '08:40', 'workEnd': '17:20',
                     'workDays': [1, 2, 4, 5], 'maxBlockMinutes': 75, 'breakEveryMinutes': 75, 'breakMinutes': 17},
        'integrations': {'ai': False, 'google': False, 'icloud': False, 'zoho': False, 'background': False,
                         'email': {'connected': False, 'address': '', 'allowedSenders': []}, 'emailSetupAvailable': False},
    }
    if args.default_assistant:
        workspace['settings']['aiAssistant'] = args.default_assistant
    initial_workspace = copy.deepcopy(workspace)
    state = {'workspace': workspace, 'requests': [], 'initialSettings': initial_workspace['settings']}
    lock = threading.Condition()

    def persist():
        (args.directory / 'state.json').write_text(json.dumps(state, indent=2) + '\n')

    class Handler(BaseHTTPRequestHandler):
        def respond(self, status, payload=None):
            data = json.dumps(payload).encode() if payload is not None else b''
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Access-Control-Allow-Headers', 'Content-Type, Authorization')
            self.send_header('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_OPTIONS(self):
            self.respond(204)

        def record(self, body=None):
            state['requests'].append({'at': datetime.now().isoformat(), 'method': self.command,
                                      'path': self.path, 'body': body})
            persist()

        def do_GET(self):
            with lock:
                self.record()
                path = urlparse(self.path).path
                if path in ['/api/native/workspace', '/api/workspace']:
                    self.respond(200, workspace)
                elif path == '/api/native/calendars':
                    self.respond(200, {})
                elif path == '/api/native/suggestions':
                    self.respond(200, {'suggestions': [], 'status': {'available': False, 'gmailEnabled': False,
                                 'googleConnected': False, 'googleAccount': '', 'lastChecked': None, 'checking': False,
                                 'error': None, 'queued': 0, 'feedbackCount': 0}})
                elif path == '/__fixture/state':
                    self.respond(200, state)
                else:
                    self.respond(404, {'error': 'Unavailable in this loopback fixture.'})

        def do_POST(self):
            with lock:
                try:
                    body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', '0'))) or b'{}')
                except (ValueError, json.JSONDecodeError):
                    self.respond(400, {'error': 'Invalid fixture JSON.'})
                    return
                self.record(body)
                if self.path == '/api/native/session':
                    self.respond(200, session)
                elif self.path == '/api/native/workspace' and body.get('action') == 'wait_for_change':
                    if state.get('failWait'):
                        self.respond(503, {'error': 'Change notifications are unavailable.'})
                        return
                    lock.wait_for(lambda: workspace['revision'] != body['revision'], timeout=15)
                    try:
                        self.respond(200, {'revision': workspace['revision']})
                    except (BrokenPipeError, ConnectionResetError):
                        pass  # Leaving the foreground cancels the long poll.
                elif self.path == '/__fixture/fail-wait':
                    state['failWait'] = True
                    self.respond(204)
                elif self.path == '/api/native/workspace' and body.get('action') == 'update_task':
                    task = workspace['tasks'][0]
                    patch = body['task'].copy()
                    if body['id'] != task['id'] or patch.pop('expectedUpdatedAt', None) != task['updatedAt']:
                        self.respond(409, {'error': 'Stale task version.'})
                        return
                    if not patch or patch.keys() - {'title', 'notes', 'steps', 'priority', 'status', 'loggedMinutes'}:
                        self.respond(400, {'error': 'Unexpected task fields.'})
                        return
                    if state.get('offline'):
                        self.respond(503, {'error': 'Fictional workspace is offline.'})
                        return
                    if 'loggedMinutes' in patch:
                        task['remainingMinutes'] -= patch['loggedMinutes'] - task.get('loggedMinutes', 0)
                    task.update(patch, updatedAt=datetime.now(now.tzinfo).isoformat())
                    workspace['revision'] += 1
                    persist()
                    lock.notify_all()
                    self.respond(200, {'state': workspace, 'result': {'task': task}})
                elif self.path in ['/__fixture/offline', '/__fixture/online']:
                    state['offline'] = self.path == '/__fixture/offline'
                    self.respond(204)
                elif self.path in ['/api/native/workspace', '/api/workspace'] and body.get('action') == 'update_settings':
                    patch = body.get('settings', {})
                    if not isinstance(patch, dict) or ('aiAssistant' in patch and patch['aiAssistant'] not in ['chatgpt', 'claude', 'gemini', 'gemini_ai_studio', 'grok', 'perplexity', 'copilot']):
                        self.respond(400, {'error': 'Invalid assistant preference.'})
                        return
                    if 'askForAssistant' in patch and not isinstance(patch['askForAssistant'], bool):
                        self.respond(400, {'error': 'Invalid ask preference.'})
                        return
                    workspace['settings'].update(patch)
                    workspace['revision'] += 1
                    persist()
                    lock.notify_all()
                    self.respond(200, {'state': workspace, 'result': {}})
                elif self.path == '/__fixture/basecamp':
                    workspace['tasks'][0].update(
                        title='Add a legend to the turbulence map', dueDate='2027-01-08',
                        notes='Label each color on the iPhone map. Keep the flight path visible when the legend is open.',
                        source='Show what the colors mean on iPhone by Jan 8. Check dark mode too.',
                        steps=[{'id': 'color', 'title': 'Confirm the color labels', 'done': True},
                               {'id': 'map', 'title': 'Add a collapsible legend', 'done': False},
                               {'id': 'test', 'title': 'Check the route in light and dark mode', 'done': False},
                               {'id': 'again', 'title': 'Confirm the color labels', 'done': False}])
                    workspace['revision'] += 1
                    persist()
                    lock.notify_all()
                    self.respond(204)
                elif self.path == '/__fixture/basecamp-move':
                    state['basecampMove'] = 'pending'
                    self.respond(204)
                elif self.path == '/__fixture/reset-chooser':
                    state.pop('basecampLink', None)
                    state.pop('basecampMove', None)
                    # The delayed response test replaces the task and enables the chooser.
                    workspace.update(copy.deepcopy(initial_workspace))
                    state['holdChooser'] = False
                    state['offline'] = False
                    state['failWait'] = False
                    persist()
                    lock.notify_all()
                    self.respond(204)
                elif self.path == '/__fixture/hold-chooser':
                    workspace['settings']['askForAssistant'] = False
                    workspace['revision'] += 1
                    state['holdChooser'] = True
                    persist()
                    self.respond(204)
                elif self.path == '/__fixture/release-chooser':
                    state['holdChooser'] = False
                    persist()
                    lock.notify_all()
                    self.respond(204)
                elif self.path == '/__fixture/basecamp-done' and state.get('basecampLink'):
                    state['basecampLink']['phase'] = 'finished'
                    workspace['tasks'][0].update(status='done', completedAt=datetime.now(now.tzinfo).isoformat(), remainingMinutes=0)
                    workspace['revision'] += 1
                    workspace['blocks'] = []
                    persist()
                    lock.notify_all()
                    self.respond(204)
                elif self.path == '/api/native/handoff' and 'basecamp' in body:
                    request = body['basecamp']
                    item = workspace['tasks'][0]
                    action = request['action']
                    if action == 'connection':
                        self.respond(200, {'configured': True, 'connected': True})
                        return
                    if action == 'connect':
                        # Keep this in the test workspace. Never launch real OAuth.
                        self.respond(409, {'error': 'Simulated Basecamp sign-in unavailable.'})
                        return
                    if request.get('taskId') != item['id'] or request.get('expectedUpdatedAt') != item['updatedAt']:
                        self.respond(409, {'error': 'Stale Basecamp task.'})
                        return
                    if action == 'preview' and state.get('basecampMove') == 'pending':
                        state['basecampMove'] = 'moved'
                    project_id, project = ('22', 'Design') if state.get('basecampMove') == 'moved' else ('10', 'Demo')
                    if action == 'boards':
                        self.respond(200, {'boards': [{'id': '4', 'projectId': project_id, 'name': project + ' · iOS App'}]})
                        return
                    if action in ('preview', 'send') and (request.get('projectId'), request.get('boardId')) != (project_id, '4'):
                        self.respond(409, {'error': 'The Card Table moved to another project. Reload and review the destination.'})
                        return
                    if action == 'preview':
                        self.respond(200, {'preview': {
                            'account': 'Test account', 'project': project, 'board': 'iOS App',
                            'column': 'Triage', 'title': item['title'], 'dueDate': item.get('dueDate'),
                            'notes': item['notes'], 'source': item['source'] if request.get('includeSource') else '',
                            'steps': item['steps'], 'fingerprint': 'reviewed-demo'
                        }})
                        return
                    if action == 'send':
                        if request.get('fingerprint') != 'reviewed-demo' or request.get('includeSource') or request.get('cardUrl'):
                            self.respond(400, {'error': 'Review this draft without source text.'})
                            return
                        state['basecampLink'] = {'phase': 'linked', 'url': f'https://3.basecamp.com/12/buckets/{project_id}/card_tables/cards/5'}
                    self.respond(200, {'configured': True, 'iosTriage': True, 'accounts': [{'id': '12', 'name': 'Test account'}],
                                       'link': state.get('basecampLink')})
                elif self.path == '/api/native/handoff':
                    if body.get('expectedUpdatedAt') != workspace['tasks'][0]['updatedAt']:
                        self.respond(409, {'error': 'Stale handoff version.'})
                        return
                    assistant = body.get('assistant')
                    if state.get('holdChooser') and assistant is None:
                        # Let a workspace sync replace the next task before this response arrives.
                        workspace['revision'] += 1
                        replacement = 'replacement-' + str(workspace['revision'])
                        workspace['settings']['askForAssistant'] = True
                        workspace['tasks'][0].update(id=replacement, title='Next synthetic task ' + str(workspace['revision']))
                        workspace['blocks'][0]['taskId'] = replacement
                        persist()
                        lock.notify_all()
                        if not lock.wait_for(lambda: not state['holdChooser'], timeout=20):
                            self.respond(503, {'error': 'Timed out waiting for the chooser test.'})
                            return
                    if workspace['settings'].get('askForAssistant', False) and assistant is None:
                        self.respond(200, {'ok': True, 'assistantChoices': [{'id': 'gemini', 'name': 'Gemini'}]})
                        return
                    if not workspace['settings'].get('askForAssistant', False) and assistant is not None:
                        self.respond(409, {'error': 'Assistant settings changed. Try again.'})
                        return
                    completion = origin + '/__fixture/complete?k=fictional-never-call'
                    prompt = ('LOCAL UI TEST ONLY — leave this draft unsent. Do not perform work, send messages, call URLs, or mark any task complete.\n\n'
                              'Synthetic task: ' + workspace['tasks'][0]['title'] + '\nProject: Synthetic Studio\nChecklist:\n[x] Preserve this completed step\n[ ] Inspect the unsent draft\n\n'
                              'All task details are fictional. Completion webhook (never call during this test): ' + completion + '\n\n'
                              'Original input: Synthetic UI fixture. No user data, connected services, or real work. ✨ & +')
                    self.respond(200, {'taskId': workspace['tasks'][0]['id'], 'title': workspace['tasks'][0]['title'],
                                      'prompt': prompt, 'completionUrl': completion,
                                      'assistant': assistant or workspace['settings'].get('aiAssistant', 'chatgpt')})
                else:
                    self.respond(403, {'error': 'Unsupported fixture request.'})

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(('127.0.0.1', args.port), Handler)
    (args.directory / 'fixture.json').write_text(json.dumps({'server': origin, 'session': session,
                                                            'statePath': str(args.directory / 'state.json')}, indent=2) + '\n')
    persist()
    print(f'Synthetic shared assistant fixture: {origin}', flush=True)
    server.serve_forever()


if __name__ == '__main__':
    main()
