#!/usr/bin/env python3
"""Test the Notes example with real, signed processes.

Builds a variant of Notes with test hooks (Debug, into build/process-test),
makes three copies of it with identities of their own, and runs their tools and
apps side by side: who is let in and who is turned away, how the app is started,
who serves, and what becomes of a long command. Nothing shows on the screen but
a Dock icon for a moment, and whatever does is reported as a failure.

    process-test.py [name ...]    only the checks whose name contains one of these

Needs signing values, see README.md.
"""
from concurrent.futures import ThreadPoolExecutor
import ctypes
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import traceback
import unicodedata

from process_lab import ADHOC_TOOL, WRONG_ID_TOOL, Child, Lane, Screen, libproc, processes_under, wait_until
from support import (APP_BINARY, NOTES, PATIENCE, ROOT, TOOL, Failure, Signer, build, clone, expect, fresh,
                     missing_signing_values, must, run)

WORK = ROOT / 'build/process-test'
SEED = ['Water the plants', 'Return the library book']

HELLO = {'type': 'handshake', 'service': 'TrimlyCLIKit', 'protocol': {'major': 1, 'minor': 0}}
ADD = {'type': 'request', 'id': '11111111-2222-3333-4444-555555555555', 'operation': 'notes.add',
       'input': {'title': 'written by an intruder'}}

# Exit statuses of the example's tool.
REMOTE, NOT_AVAILABLE, UNREADABLE, IDENTITY, CANCELLED = 1, 69, 76, 77, 130


def frames(*messages):
    data = b''
    for message in messages:
        payload = json.dumps(message).encode()
        data += len(payload).to_bytes(4, 'big') + payload
    return data


def with_socket(connection, *command):
    """Starts `command` with the connection as its descriptor 3."""
    descriptor = connection.fileno()
    return Child(['/bin/sh', '-c', f'exec "$@" 3>&{descriptor}', 'sh', *map(str, command)],
                 pass_fds=[descriptor], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def application_type(pid):
    """What the system takes the app for: Foreground (with a Dock icon) or UIElement."""
    text = must('/usr/bin/lsappinfo', 'info', '-only', 'ApplicationType', '-app', str(pid))
    found = re.search(r'type="(\w+)"', text) or re.search(r'"(?:LS)?ApplicationType"="(\w+)"', text)
    expect(found, f'lsappinfo does not say what {pid} is: {text}')
    return found[1]


def composed(text):
    """The same letters as this script writes them: a path from the system can spell
    "ü" as two characters."""
    return unicodedata.normalize('NFC', text)


def open_descriptors(pid):
    size = libproc.proc_pidinfo(pid, 1, ctypes.c_uint64(0), None, 0)  # PROC_PIDLISTFDS
    buffer = ctypes.create_string_buffer(size * 2)
    used = libproc.proc_pidinfo(pid, 1, ctypes.c_uint64(0), buffer, len(buffer))
    expect(used > 0, f'cannot count the descriptors of {pid}')
    return used // 8  # struct proc_fdinfo


def memory_footprint(pid):
    """In bytes, as Activity Monitor counts it (ri_phys_footprint of proc_pid_rusage)."""
    buffer = (ctypes.c_uint64 * 32)()
    expect(libproc.proc_pid_rusage(pid, 0, buffer) == 0, f'cannot measure {pid}')
    return buffer[9]  # after a 16 byte uuid, the eighth number


class Run:
    def __init__(self, signer, products, screen):
        self.signer = signer
        self.products = products
        self.screen = screen
        self.reopened = set()  # the apps that were meant to show a window

    def second_copy(self, lane):
        return clone(lane.app, lane.folder / 'second')


# Lane a: who is let in

def accepted(run_, lane):
    """both directions accept: sandboxed, by real path, symlink and name, outside /Applications"""
    lane.reset()
    for binary in (lane.app, lane.tool):
        entitlements = must('/usr/bin/codesign', '-d', '--entitlements', '-', '--xml', binary)
        expect('com.apple.security.app-sandbox' in entitlements, f'{binary} is not sandboxed')
    expect(not str(lane.app).startswith('/Applications') and ' ' in str(lane.app) and 'ü' in str(lane.app),
           f'the app should lie in an unusual path: {lane.app}')

    expect(lane.titles() == SEED, 'the list is not the app\'s')
    folder = fresh(lane.folder / 'bin')
    link_tool = NOTES / 'link-tool.sh'
    must(link_tool, lane.app, folder)
    link = folder / 'notes'
    expect(link.is_symlink() and link.resolve() == lane.tool.resolve(), 'link-tool.sh made no link to the tool')
    expect(lane.titles(tool=link, cwd='/') == SEED, 'through a symbolic link')
    environment = dict(os.environ, PATH=f'{folder}:/usr/bin:/bin')
    result = run('/usr/bin/env', 'notes', 'list', env=environment, cwd='/')
    expect(result.returncode == 0 and result.stdout.splitlines() == SEED, f'by name through the PATH: {result.stderr}')
    must(link_tool, '--remove', folder)
    expect(not link.is_symlink(), 'link-tool.sh --remove left the link')

    exported = lane.succeed('export', '1')
    expect('/Library/Containers/' in exported, f'the app does not run in its sandbox: {exported}')
    doctor = lane.succeed('doctor')
    expect(f'path      {lane.app}' in composed(doctor) and 'notes.add, notes.export, notes.list, notes.status' in doctor, doctor)
    expect(lane.count('launch pid=') == 1, 'the app should have been started once')


def moved(run_, lane):
    """the tool finds its app after the bundle was moved"""
    lane.reset()
    home = lane.app
    lane.app = lane.folder / 'moved ✓' / 'Notes.app'
    lane.app.parent.mkdir(exist_ok=True)
    home.rename(lane.app)
    try:
        expect(lane.titles() == SEED, 'the moved app does not answer its tool')
        expect(f'path      {lane.app}' in composed(lane.succeed('doctor')), 'another app answered')
        lane.stop_processes()
    finally:
        lane.app.rename(home)
        lane.app = home


def writing(run_, lane):
    """writing from the tool is refused until somebody allows it in the app"""
    lane.start()
    refused = lane.fail_with(REMOTE, 'writing-not-allowed', 'add', 'Buy milk')
    expect('Turn on' in refused.stderr, f'no advice: {refused.stderr}')
    expect(lane.titles() == SEED, 'a refused command changed the notes')
    lane.control('writing', 'on')
    lane.succeed('add', 'Buy milk')
    expect(lane.titles() == SEED + ['Buy milk'], 'the note is missing')


def intruders(run_, lane):
    """the app turns away other signers, ad hoc code, exec and fork tricks, and runs nothing"""
    lane.start()
    lane.control('writing', 'on')  # a request that got through would now add a note
    pid = lane.pid()

    def turned_away(what, reason, attack):
        rejected, answered = lane.count('peerRejected'), lane.count('replySent')
        attack()
        lane.wait_for_event('peerRejected', rejected + 1)
        recorded = [line for line in lane.events() if 'peerRejected' in line][-1]
        expect(reason in recorded, f'{what}: turned away for another reason: {recorded}')
        expect(lane.count('replySent') == answered, f'{what}: the app answered a request')

    def stopped_app(write):
        """A connection of the right tool, written to by others while the app cannot look."""
        os.kill(pid, signal.SIGSTOP)
        try:
            connection = lane.take_socket('give-connection')
            writer = write(connection)
        finally:
            os.kill(pid, signal.SIGCONT)
        return connection, writer

    def refusal_on(connection, writer):
        connection.settimeout(PATIENCE)
        answer = connection.recv(65536)
        expect(b'tool-rejected' in answer, f'the refusal does not say so: {answer!r}')
        connection.close()
        if writer:
            writer.release()

    turned_away('a tool signed with another identifier', 'peerSignatureRejected', lambda: lane.fail_with(
        IDENTITY, 'tool-rejected', 'add', 'evil', tool=lane.app / WRONG_ID_TOOL))

    # An ad hoc copy of the tool does not even try: it has no team to expect of the app.
    lane.fail_with(IDENTITY, 'missing-team', 'add', 'evil', tool=lane.app / ADHOC_TOOL)

    def adhoc():
        def write(connection):
            writer = with_socket(connection, lane.app / ADHOC_TOOL, 'test', 'write-fd', frames(HELLO, ADD).hex())
            writer.wait_for_line('stdout', 'written')
            return writer
        refusal_on(*stopped_app(write))
    turned_away('an ad hoc signed peer', 'peerSignatureRejected', adhoc)

    def apple_signed():
        # Unsigned code does not run on Apple silicon; this is a peer signed by someone else.
        def write(connection):
            connection.sendall(frames(HELLO, ADD))
        refusal_on(*stopped_app(write))
    turned_away('a peer signed by someone else', 'peerSignatureRejected', apple_signed)

    def write_then_exec():
        script = 'import os, sys; os.write(3, bytes.fromhex(sys.argv[1])); os.execv(sys.argv[2], sys.argv[2:])'

        def write(connection):
            writer = with_socket(connection, sys.executable, '-c', script, frames(HELLO, ADD).hex(),
                                 lane.tool, 'test', 'sleep')
            writer.wait_for_line('stdout', 'ready')
            return writer
        rejected = lane.count('peerRejected')
        connection, writer = stopped_app(write)
        # The tool that holds the socket now stays until the app has judged it.
        lane.wait_for_event('peerRejected', rejected + 1)
        connection.close()
        writer.release()
    # Its signature is right by then: what gives it away is that it spoke before the app did.
    turned_away('a process that writes and then becomes the right tool', 'unexpectedClientMessage', write_then_exec)

    def forked_child():
        output = lane.test('forked-child', 'evil')
        expect('"type":"handshake"' in output and 'tool-rejected' in output, f'unexpected answers: {output}')
    turned_away('a child that writes on a verified connection', 'peerChanged', forked_child)

    expect(lane.titles() == SEED, 'one of the intruders changed the notes')
    expect(lane.count('launch pid=') == 1 and lane.pid() == pid, 'the app was started again')


def another_copy(run_, lane):
    """the tool of another copy of the app does not use this one, and starts nothing"""
    lane.start()
    other = run_.second_copy(lane) / TOOL
    answered = lane.count('replySent')
    result = lane.fail_with(IDENTITY, 'different-app-copy', 'list', tool=other)
    expect(str(lane.app) in composed(result.stderr), f'it does not say which copy runs: {result.stderr}')
    lane.fail_with(IDENTITY, 'different-app-copy', '--no-launch', 'list', tool=other)
    expect(lane.count('replySent') == answered, 'the other copy\'s tool got an answer')
    expect(lane.count('launch pid=') == 1 and len(lane.pids()) == 1, 'something was started')


def impostors(run_, lane):
    """the tool sends nothing to a server that is not its app, and starts nothing"""
    lane.reset()
    # Signed by the same team, under another identifier.
    impostor = lane.spawn('test', 'serve-impostor', tool=lane.app / WRONG_ID_TOOL)
    impostor.wait_for_line('stdout', 'listening')
    lane.fail_with(IDENTITY, 'app-rejected', 'list')
    impostor.release()

    # Not signed by the team at all: this script, on a listening socket that the tool made.
    listener = lane.take_socket('give-listener')
    # The kernel names whoever used a socket last: from now on that is this script, and
    # no longer the tool, which has ended.
    listener.listen(8)
    received = []

    def serve():
        connection, _ = listener.accept()
        with connection:
            connection.settimeout(PATIENCE)
            received.append(connection.recv(65536))

    server = threading.Thread(target=serve, daemon=True)
    server.start()
    lane.fail_with(IDENTITY, 'app-rejected', 'list')
    server.join(timeout=PATIENCE)
    listener.close()
    expect(received == [b''], f'the tool sent something to a stranger: {received!r}')
    expect(not lane.pids() and lane.count('launch pid=') == 0, 'the app was started')


# Lane b: how the app is started, and who serves

def not_launching(run_, lane):
    """--no-launch and doctor start nothing"""
    lane.reset()
    lane.fail_with(NOT_AVAILABLE, 'app-not-running', '--no-launch', 'list')
    lane.fail_with(NOT_AVAILABLE, 'app-not-running', 'doctor')
    expect(not lane.pids() and lane.count('launch pid=') == 0, 'the app was started')


def cold_start(run_, lane):
    """a cold start gives a background app without window or Dock icon"""
    lane.reset()
    result = lane.notes('list')
    expect(result.returncode == 0 and 'Starting Notes…' in result.stderr, f'{result.returncode} {result.stderr}')
    pid = lane.pid()
    expect(lane.count('mode=background') == 1, f'not started in the background: {lane.events()}')
    expect(application_type(pid) == 'UIElement', f'the app is {application_type(pid)}')
    expect(run_.screen.windows_of(pid) == [], 'the background app shows a window')
    state = lane.endpoint()
    expect(state == {'socket': True, 'ownerLockHeld': True, 'launchLockHeld': False, 'ticket': False},
           f'after the start: {state}')


def four_at_once(run_, lane):
    """four tools at once start the app once"""
    lane.reset()
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda _: lane.notes('list'), range(4)))
    expect(all(r.returncode == 0 for r in results), str([r.stderr for r in results]))
    expect(lane.count('launch pid=') == 1 and len(lane.pids()) == 1, f'started more than once: {lane.events()}')
    state = lane.endpoint()
    expect(not state['launchLockHeld'] and not state['ticket'], f'after the start: {state}')


def not_serving(run_, lane):
    """an app that runs without serving is waited for, not opened again"""
    lane.reset()
    lane.configure('silent', 'no-serve')
    lane.open_app()
    result = lane.fail_with(NOT_AVAILABLE, 'app-not-serving', 'list', startup=2)
    expect('Waiting for Notes…' in result.stderr, result.stderr)
    lane.fail_with(NOT_AVAILABLE, 'app-not-serving', '--no-launch', 'list')
    expect(lane.count('launch pid=') == 1, 'the app was opened again')
    expect(not lane.endpoint()['ticket'], 'a ticket was left behind')


def ends_while_waited_for(run_, lane):
    """a copy that ends while it is waited for is started again"""
    lane.reset()
    lane.configure('silent', 'no-serve')
    lane.open_app()
    first = lane.pid()
    tool = lane.spawn('list', startup=15)
    tool.wait_for_line('stderr', 'Waiting for Notes…')
    lane.configure('silent')
    os.kill(first, signal.SIGKILL)
    expect(tool.result() == 0 and tool.lines['stdout'] == SEED, tool.text('stderr'))
    expect(lane.count('mode=background') == 1 and lane.pid() != first, f'{lane.events()}')


def never_answers(run_, lane):
    """an app that is started and never answers gives up in time, and leaves nothing behind"""
    lane.reset()
    lane.configure('no-serve')
    lane.fail_with(NOT_AVAILABLE, 'app-start-timeout', 'list', startup=3)
    expect(lane.count('mode=background') == 1, f'{lane.events()}')
    state = lane.endpoint()
    expect(not state['launchLockHeld'] and not state['ticket'], f'after giving up: {state}')


def cannot_start(run_, lane):
    """an app that the system cannot start is reported in its words, without an alert"""
    lane.reset()
    broken = clone(lane.app, lane.folder / 'broken')
    lane.set_info('LSMinimumSystemVersion', '99.0', app=broken)
    lane.seal(broken, run_.signer)
    started = time.monotonic()
    result = lane.fail_with(NOT_AVAILABLE, 'app-open-failed', 'list', tool=broken / TOOL, startup=10)
    expect(time.monotonic() - started < 10, 'it took the whole time limit')
    expect(re.search(r'could not be opened: \S', result.stderr), f'without the system\'s text: {result.stderr}')
    expect(not lane.pids(), 'something runs')
    state = lane.endpoint()
    expect(not state['launchLockHeld'] and not state['ticket'], f'after the failure: {state}')


def cancelled_start(run_, lane):
    """Ctrl-C while the app starts ends the tool and cleans up"""
    lane.reset()
    lane.configure('serve-delay=30')
    tool = lane.spawn('list')
    tool.wait_for_line('stderr', 'Starting Notes…')
    lane.wait_for_event('launch pid=')
    tool.send_signal(signal.SIGINT)
    expect(tool.result(timeout=10) == CANCELLED and '[cancelled]' in tool.text('stderr'), tool.text('stderr'))
    state = lane.endpoint()
    expect(not state['launchLockHeld'] and not state['ticket'], f'after the cancel: {state}')


def stale_socket(run_, lane):
    """the socket a killed app leaves behind does not get in the way"""
    lane.start()
    os.kill(lane.pid(), signal.SIGKILL)
    wait_until('the app to end', lambda: not lane.pids())
    state = lane.endpoint()
    expect(state['socket'] and not state['ownerLockHeld'], f'no stale socket: {state}')
    expect(lane.titles() == SEED and lane.count('launch pid=') == 2, f'{lane.events()}')


def tickets(run_, lane):
    """only a fresh ticket for this app, with its lock held, gives a background start"""
    for kind, locked, mode in (('valid', True, 'background'), ('valid', False, 'interactive'),
                               ('corrupt', True, 'interactive'), ('expired', True, 'interactive'),
                               ('foreign', True, 'interactive')):
        lane.reset()
        lane.configure('silent', 'no-serve')
        holder = None
        if locked:
            holder = lane.spawn('test', 'hold', 'launch')
            holder.wait_for_line('stdout', 'held')
        lane.test('ticket', kind)
        lane.open_app()
        what = f'a {kind} ticket, lock {"held" if locked else "free"}'
        expect(lane.count(f'mode={mode}') == 1, f'{what}: expected {mode}: {lane.events()}')
        expect(not lane.endpoint()['ticket'], f'{what}: it was not deleted')
        if holder:
            holder.release()


def second_copy(run_, lane):
    """a second copy of the app takes over when the owner is killed"""
    lane.reset()
    lane.succeed('list')
    first = lane.pid()
    other = run_.second_copy(lane)
    lane.configure('silent')
    lane.open_app(other)
    expect(len(lane.pids()) == 2 and lane.count('serving') == 1, f'{lane.events()}')
    lane.fail_with(IDENTITY, 'different-app-copy', 'list', tool=other / TOOL)

    os.kill(first, signal.SIGKILL)
    lane.wait_for_event('serving, tookOver=true', timeout=10)
    expect(lane.titles(tool=other / TOOL) == SEED, 'the second copy does not answer')
    lane.fail_with(IDENTITY, 'different-app-copy', 'list')


def idle_exit(run_, lane):
    """an app the tool started quits by itself once idle, not while it works"""
    lane.reset()
    lane.configure('idle=2')
    output = lane.succeed('export', '35')  # longer than the idle limit
    expect('35 of 35' in output, output)
    wait_until('the idle app to quit', lambda: not lane.pids(), 15)
    expect(lane.count('quit') == 1, f'it did not quit properly: {lane.events()}')
    state = lane.endpoint()
    expect(not state['socket'] and not state['ownerLockHeld'], f'after it quit: {state}')


def reopened(run_, lane):
    """opening the background app makes it an ordinary one, which stays"""
    lane.reset()
    lane.configure('idle=3')
    lane.succeed('list')
    pid = lane.pid()
    run_.reopened.add(pid)
    must('/usr/bin/open', '-g', lane.app)  # reopen, without bringing it to the front
    try:
        lane.wait_for_event('window')
        windows = run_.screen.windows_of(pid)
        expect(windows and set(windows) == {0}, f'expected one invisible window: {windows}')
        expect(application_type(pid) == 'Foreground', f'the app is still {application_type(pid)}')
    finally:
        lane.control('close-windows')
    time.sleep(4.5)  # past the idle limit, which no longer applies
    expect(lane.pids() == [pid], 'it quit')
    windows = run_.screen.windows_of(pid)
    expect(windows == [], f'the window is still there: {windows}')
    lane.stop_processes()


# Lane c: what becomes of a command

def progress(run_, lane):
    """a long command reports progress and delivers its result"""
    lane.start()
    result = lane.notes('export', '20')
    expect(result.returncode == 0 and '20 of 20 pages in ' in result.stdout, result.stderr)
    reports = [line for line in result.stderr.splitlines() if line.startswith('exported ')]
    expect(len(reports) > 5 and reports[-1] == 'exported 20 of 20', f'{reports}')


def long_export(lane, pages):
    tool = lane.spawn('export', pages)
    tool.wait_for_line('stderr', f'exported 3 of {pages}')
    return tool


def interrupted(run_, lane):
    """the first Ctrl-C asks the app to stop and reports how far it came"""
    lane.start()
    tool = long_export(lane, 100)
    tool.send_signal(signal.SIGINT)
    expect(tool.result() == CANCELLED, f'{tool.returncode} {tool.text("stderr")[-300:]}')
    found = re.search(r'^(\d+) of 100 pages', tool.text('stdout'))
    expect(found and 3 <= int(found[1]) < 100, f'no partial result: {tool.text("stdout")}')
    expect('Cancelling' in tool.text('stderr') and lane.count('cancelRequested') == 1, f'{lane.events()}')


def interrupted_twice(run_, lane):
    """the second Ctrl-C quits without waiting for an app that does not answer"""
    lane.start()
    tool = long_export(lane, 100)
    pid = lane.pid()
    os.kill(pid, signal.SIGSTOP)
    try:
        tool.send_signal(signal.SIGINT)
        tool.wait_for_line('stderr', 'Cancelling')
        time.sleep(0.3)
        expect(tool.poll() is None, 'the first Ctrl-C did not wait for the app')
        tool.send_signal(signal.SIGINT)
        expect(tool.result(timeout=10) == CANCELLED and not tool.text('stdout'), tool.text('stdout'))
    finally:
        os.kill(pid, signal.SIGCONT)
    expect(lane.titles() == SEED, 'the app does not answer any more')


def killed_tool(run_, lane):
    """a killed tool cancels its command in the app"""
    lane.start()
    tool = long_export(lane, 100)
    tool.kill()
    tool.result()
    lane.wait_for_event('connectionEnded at handler')
    expect(lane.titles() == SEED, 'the app does not answer any more')


def stopped_tool(run_, lane):
    """a tool that is stopped for a while (Ctrl-Z) still gets everything"""
    lane.start()
    tool = long_export(lane, 30)
    tool.send_signal(signal.SIGSTOP)
    time.sleep(4)  # longer than the export
    tool.send_signal(signal.SIGCONT)
    expect(tool.result() == 0 and '30 of 30' in tool.text('stdout'), tool.text('stderr')[-300:])


def too_large(run_, lane):
    """an answer over the limit is reported as such, and nothing else breaks"""
    lane.start()
    lane.control('writing', 'on')
    for _ in range(3):
        lane.succeed('add', 'x' * 400_000)
    lane.fail_with(UNREADABLE, 'output-too-large', 'list')
    first_two = json.loads(lane.succeed('list', '--json', '--limit', '2'))
    expect([note['title'] for note in first_two] == SEED, 'a small answer does not come through')


def switched_off(run_, lane):
    """switching the service off refuses new commands and lets the running one end"""
    lane.start()
    tool = long_export(lane, 30)
    lane.control('service', 'off')
    lane.fail_with(REMOTE, 'service-disabled', 'list')
    expect('service   off' in lane.succeed('doctor'), 'doctor does not say that it is off')
    status = lane.succeed('status')
    expect('command-line tool  off' in status, f'the one command that still works says: {status}')
    expect(tool.result() == 0 and '30 of 30' in tool.text('stdout'), tool.text('stderr')[-300:])
    lane.control('service', 'on')
    expect(lane.titles() == SEED, 'it stays off')


def busy_app(run_, lane):
    """a busy main thread delays the command, not the handshake"""
    lane.start()
    lane.test('control', 'block-main', '4')
    os.kill(lane.pid(), signal.SIGUSR1)
    lane.wait_for_event('main thread blocked')
    started = time.monotonic()
    lane.succeed('doctor')
    handshake = time.monotonic() - started
    lane.succeed('list')
    answered = time.monotonic() - started
    expect(handshake < 2 < answered, f'handshake after {handshake:.1f} s, answer after {answered:.1f} s')


def many_calls(run_, lane):
    """300 commands leave no descriptors and hardly any memory behind"""
    lane.start()
    pid = lane.pid()

    def calls(count):
        with ThreadPoolExecutor(4) as pool:
            results = list(pool.map(lambda _: lane.notes('--no-launch', 'list'), range(count)))
        failed = [r.stderr for r in results if r.returncode != 0]
        expect(not failed, f'{len(failed)} of {count} failed: {failed[:1]}')
        time.sleep(1)

    calls(40)
    descriptors, memory = open_descriptors(pid), memory_footprint(pid)
    calls(300)
    more_descriptors = open_descriptors(pid) - descriptors
    more_memory = (memory_footprint(pid) - memory) / 1e6
    expect(more_descriptors <= 3 and more_memory <= 8,
           f'the app grew by {more_descriptors} descriptors and {more_memory:.1f} MB')
    return f'{more_descriptors:+d} descriptors, {more_memory:+.1f} MB'


def updated(run_, lane):
    """after an update under a running app the tool refuses, says what to do, and works once it quit"""
    lane.start()
    old_app = lane.pid()
    update = clone(lane.app, lane.folder / 'update')
    lane.set_info('CFBundleVersion', '2', app=update)
    tool = (update / TOOL).read_bytes()
    old = b'<key>CFBundleVersion</key>\n\t<string>1</string>'
    expect(tool.count(old) == 1, 'the version in the tool\'s Info.plist is not where it was')
    (update / TOOL).write_bytes(tool.replace(old, old.replace(b'>1<', b'>2<')))
    lane.seal(update, run_.signer)

    # As an installer does it: the old bundle goes aside, the new one takes its place.
    aside = fresh(lane.folder / 'old') / 'Notes.app'
    lane.app.rename(aside)
    update.rename(lane.app)
    expect(lane.succeed('--version') == '1.0 (2)\n', 'the new tool is not in place')
    answered = lane.count('replySent')

    def refused(code):
        result = lane.fail_with(IDENTITY, code, 'list')
        expect('quit Notes' in result.stderr, f'no advice: {result.stderr}')

    # The running app's code is now the bundle that was moved.
    refused('different-app-copy')
    shutil.rmtree(aside)
    # Its files are gone: its signature cannot be checked any more.
    refused('app-rejected')
    expect(lane.count('replySent') == answered and lane.count('launch pid=') == 1, f'{lane.events()}')

    os.kill(old_app, signal.SIGKILL)  # the person quits it
    wait_until('the old app to end', lambda: not lane.pids())
    expect(lane.titles() == SEED, 'the new app does not answer')
    expect('app       1.0 (2)' in lane.succeed('doctor'), 'the old app answered')
    return 'as different-app-copy and app-rejected, not app-version-mismatch'


LANES = {
    'a': [accepted, moved, writing, intruders, another_copy, impostors],
    'b': [not_launching, cold_start, four_at_once, not_serving, ends_while_waited_for, never_answers, cannot_start,
          cancelled_start, stale_socket, tickets, second_copy, idle_exit, reopened],
    'c': [progress, interrupted, interrupted_twice, killed_tool, stopped_tool, too_large, switched_off, busy_app,
          many_calls, updated],
}

printing = threading.Lock()


def say(line):
    with printing:
        print(line, flush=True)


def run_lane(run_, lane, checks, failures):
    for check in checks:
        name = check.__name__.replace('_', ' ')
        started = time.monotonic()
        try:
            note = check(run_, lane)
            say(f'ok    {name:<21} {check.__doc__}' + (f' ({note})' if note else '')
                + f'  [{time.monotonic() - started:.1f} s]')
        except Exception as error:
            failures.append(name)
            detail = str(error) if isinstance(error, (Failure, subprocess.TimeoutExpired)) else traceback.format_exc()
            say(f'FAIL  {name:<21} {check.__doc__}\n      {detail}')
            try:
                say('      the app recorded: ' + ' | '.join(lane.events()[-8:]))
            except Exception as also:
                say(f'      (no events: {also})')
    lane.stop_processes()


def main():
    if missing_signing_values():
        return 2
    wanted = sys.argv[1:]
    chosen = {name: [c for c in checks if not wanted or any(w in c.__name__ for w in wanted)]
              for name, checks in LANES.items()}
    screen = None
    lanes = [Lane(name, WORK) for name, checks in chosen.items() if checks]
    failures = []
    started = time.monotonic()
    try:
        WORK.mkdir(parents=True, exist_ok=True)
        for lane in lanes:
            lane.stop_processes()  # left by a run that was cut off
        built, products = build(WORK, 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG NOTES_PROCESS_TEST')
        signer = Signer(built, WORK / 'signing')
        for lane in lanes:
            lane.install(built, products, signer, rogues=lane.name == 'a')
        screen = Screen(WORK)
        run_ = Run(signer, products, screen)
        say(f'ok    built and installed in {time.monotonic() - started:.0f} s')

        threads = [threading.Thread(target=run_lane, args=(run_, lane, chosen[lane.name], failures), daemon=True)
                   for lane in lanes]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()

        shown = {(path, alpha) for pid, path, alpha in screen.seen if alpha != 0 or pid not in run_.reopened}
        for what, found in (('an alert or prompt appeared', screen.alerts), ('a test process showed a window', shown)):
            if found:
                failures.append(what)
                say(f'FAIL  screen                {what}: {sorted(found)}')
        if not screen.alerts and not shown:
            say(f'ok    screen                no alert, and no window but the invisible one of the reopen check'
                f'  [{screen.looks} looks]')
    except (Failure, subprocess.TimeoutExpired) as error:
        say(f'FAIL  {error}')
        return 1
    finally:
        for lane in lanes:
            lane.stop_processes()
        if screen:
            screen.stop()
    say(f'{"FAIL" if failures else "ok  "}  process tests         '
        + (f'{len(failures)} failed: {", ".join(failures)}' if failures else 'all passed')
        + f' in {time.monotonic() - started:.0f} s')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
