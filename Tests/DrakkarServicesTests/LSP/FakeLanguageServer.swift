import Foundation

/// A tiny language server in Python for round-trip tests: it frames messages like a real one,
/// keeps documents in sync from incremental edits and echoes what it knows in its answers.
enum FakeLanguageServer {
    static let script = #"""
        import json
        import os
        import sys
        import time

        docs = {}
        versions = {}
        order = 'ok'
        config = None
        refreshed = False


        def read():
            headers = {}
            while True:
                line = sys.stdin.buffer.readline()
                if not line:
                    return None
                line = line.strip()
                if not line:
                    break
                name, _, value = line.partition(b':')
                headers[name.strip().lower()] = value.strip()
            return json.loads(sys.stdin.buffer.read(int(headers[b'content-length'])))


        def send(message):
            message['jsonrpc'] = '2.0'
            body = json.dumps(message).encode('utf-8')
            sys.stdout.buffer.write(b'Content-Length: %d\r\n\r\n' % len(body) + body)
            sys.stdout.buffer.flush()


        def offset(text, position):
            lines = text.split('\n')
            return sum(len(line) + 1 for line in lines[:position['line']]) + position['character']


        def apply(text, change):
            if 'range' not in change:
                return change['text']
            start = offset(text, change['range']['start'])
            end = offset(text, change['range']['end'])
            return text[:start] + change['text'] + text[end:]


        def change(params):
            global order
            uri = params['textDocument']['uri']
            version = params['textDocument']['version']
            if version != versions.get(uri, 0) + 1:
                order = 'broken at %d after %d' % (version, versions.get(uri, 0))
            versions[uri] = version
            for edit in params['contentChanges']:
                docs[uri] = apply(docs[uri], edit)


        def span(line, start, end):
            return {'start': {'line': line, 'character': start}, 'end': {'line': line, 'character': end}}


        def say(uri, words):
            send({'method': 'textDocument/publishDiagnostics', 'params': {
                'uri': uri, 'diagnostics': [{'range': span(0, 0, 1), 'message': words}]}})


        def will_rename(ident, file):
            old = file['oldUri']
            if old.endswith('slow.fake'):
                # Says it started, so a test can cancel while it works, and says so when the cancel comes.
                say(old, 'renaming')
                while True:
                    late = read()
                    if late is None:
                        break
                    if late.get('method') == '$/cancelRequest' and late['params']['id'] == ident:
                        say(old, 'cancelled')
                        break
                send({'id': ident, 'error': {'code': -32800, 'message': 'cancelled'}})
            elif old.endswith('nothing.fake'):
                send({'id': ident, 'result': None})
            elif old.endswith('garbage.fake'):
                send({'id': ident, 'result': 'nonsense'})
            else:
                # Echoes both URIs as it read them.
                send({'id': ident, 'result': {'changes': {
                    old: [{'range': span(0, 0, 3), 'newText': file['newUri']}]}}})


        while True:
            message = read()
            if message is None:
                break
            method = message.get('method')
            ident = message.get('id')
            params = message.get('params') or {}
            if method == 'initialize':
                sys.stderr.write('fake server starting\n')
                sys.stderr.flush()
                capabilities = {
                    'textDocumentSync': {'openClose': True, 'change': 2, 'save': True},
                    'completionProvider': {'triggerCharacters': ['.'], 'resolveProvider': True},
                    'signatureHelpProvider': {'triggerCharacters': ['(']},
                    'definitionProvider': True,
                    'semanticTokensProvider': {'full': True, 'legend': {
                        'tokenTypes': ['function', 'keyword'], 'tokenModifiers': ['declaration']}},
                }
                if not os.environ.get('FAKE_NO_RENAME'):
                    filters = {'filters': [{'scheme': 'file', 'pattern': {'glob': '**/*.fake', 'matches': 'file'}}]}
                    capabilities['workspace'] = {'fileOperations': {'willRename': filters, 'didRename': filters}}
                send({'id': ident, 'result': {'capabilities': capabilities}})
            elif method == 'initialized':
                if os.environ.get('FAKE_LATE_SHUTDOWN'):
                    with open(os.environ['FAKE_LATE_SHUTDOWN'], 'w') as pid:
                        pid.write(str(os.getpid()))
                if os.environ.get('FAKE_STOP_READING'):
                    # A wedged server: alive, but never reads stdin again, so the pipe fills up.
                    time.sleep(600)
                if os.environ.get('FAKE_BREAK_FRAMING'):
                    # A server that prints a header no LSP client can read and runs on: it says its
                    # pid and keeps going.
                    with open(os.environ['FAKE_BREAK_FRAMING'], 'w') as pid:
                        pid.write(str(os.getpid()))
                    sys.stdout.buffer.write(b'Log: starting\r\n\r\n')
                    sys.stdout.buffer.flush()
                    time.sleep(600)
                send({'id': 'cfg', 'method': 'workspace/configuration',
                      'params': {'items': [{'section': 'fake.option'}]}})
                if os.environ.get('FAKE_SLOW_INDEXING'):
                    # Indexing that never ends: a share on the begin, then a report without the title.
                    send({'method': '$/progress', 'params': {'token': 1, 'value': {
                        'kind': 'begin', 'title': 'Indexing', 'percentage': 10}}})
                    send({'method': '$/progress', 'params': {'token': 1, 'value': {
                        'kind': 'report', 'message': '3/7 files', 'percentage': 42}}})
                else:
                    send({'method': '$/progress', 'params': {'token': 1, 'value': {'kind': 'begin', 'title': 'Indexing'}}})
                    send({'method': '$/progress', 'params': {'token': 1, 'value': {'kind': 'end'}}})
            elif ident == 'cfg' and method is None:
                config = message.get('result')
            elif method == 'textDocument/didOpen':
                document = params['textDocument']
                docs[document['uri']] = document['text']
                versions[document['uri']] = document['version']
                send({'method': 'textDocument/publishDiagnostics', 'params': {
                    'uri': document['uri'], 'version': document['version'],
                    'diagnostics': [{'range': span(0, 0, 3), 'severity': 2, 'message': 'opened'}]}})
            elif method == 'textDocument/didChange':
                change(params)
            elif method == 'textDocument/didSave':
                send({'method': 'textDocument/publishDiagnostics', 'params': {
                    'uri': params['textDocument']['uri'], 'diagnostics': []}})
            elif method == 'textDocument/completion':
                uri = params['textDocument']['uri']
                position = params['position']
                send({'id': ident, 'result': {'isIncomplete': False, 'items': [
                    {'label': 'text:' + docs.get(uri, '').replace('\n', '|')},
                    {'label': 'at:%d:%d' % (position['line'], position['character'])},
                    {'label': 'config:' + json.dumps(config)},
                    {'label': 'order:' + order},
                    {'label': 'alpha', 'data': {'id': 1}},
                ]}})
            elif method == 'completionItem/resolve':
                item = dict(params)
                item['detail'] = 'resolved %s' % json.dumps(params.get('data'))
                item['additionalTextEdits'] = [{'range': span(0, 0, 0), 'newText': 'import alpha\n'}]
                send({'id': ident, 'result': item})
            elif method == 'textDocument/definition':
                send({'id': ident, 'result': [{'uri': params['textDocument']['uri'], 'range': span(1, 4, 9)}]})
            elif method == 'textDocument/semanticTokens/full':
                uri = params['textDocument']['uri']
                if docs.get(uri, '').startswith('slow'):
                    # Says it started, so a test can change the text while it works.
                    send({'method': 'textDocument/publishDiagnostics', 'params': {
                        'uri': uri, 'diagnostics': [{'range': span(0, 0, 1), 'message': 'colouring'}]}})
                    # Answers only once the text changed, so the answer comes late however slow the test runs.
                    while True:
                        late = read()
                        if late is None:
                            break
                        if late.get('method') == 'textDocument/didChange':
                            change(late.get('params') or {})
                            break
                # The first word of the first two lines: a declared function, then a keyword.
                lines = docs.get(uri, '').split('\n')
                send({'id': ident, 'result': {'data': [
                    0, 0, len(lines[0].split(' ')[0]), 0, 1, 1, 0, len(lines[1].split(' ')[0]), 1, 0]}})
                if not refreshed:
                    # As a server that finished indexing: the colours it gave may be out of date.
                    refreshed = True
                    send({'id': 'refresh', 'method': 'workspace/semanticTokens/refresh'})
            elif method == 'textDocument/signatureHelp':
                send({'id': ident, 'result': {'signatures': [
                    {'label': 'f(a, b)', 'parameters': [{'label': 'a'}, {'label': 'b'}]}], 'activeParameter': 1}})
            elif method == 'workspace/willRenameFiles':
                will_rename(ident, params['files'][0])
            elif method == 'workspace/didRenameFiles':
                file = params['files'][0]
                say(file['newUri'], 'renamed from ' + file['oldUri'])
            elif method == 'shutdown':
                if os.environ.get('FAKE_LATE_SHUTDOWN'):
                    # Answers only after the client stopped waiting.
                    time.sleep(1)
                send({'id': ident, 'result': None})
            elif method == 'exit':
                break
            elif ident is not None and method is not None:
                send({'id': ident, 'error': {'code': -32601, 'message': method + ' not supported'}})
        """#
}
