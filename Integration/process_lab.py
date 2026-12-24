"""One copy of the Notes test app and the things process-test.py does with it.

Every copy lives in a folder named lane-<x> and is signed with identifiers and
an App Group of its own, so that the copies run side by side without meeting
each other or the Notes that somebody runs on this Mac.

This script has no App Group entitlement. It never opens a file in a container:
the tool does that for it (`notes test ...`), or the system would ask the person
at the screen.
"""
import ctypes
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import socket
import subprocess
import threading
import time
import unicodedata

from support import (APP_BINARY, LIBRARY, PATIENCE, TOOL, Failure, clone, expect, must, remove_debug_runpaths, run)

WRONG_ID_TOOL = Path('Contents/Helpers/notes-wrong-id')
ADHOC_TOOL = Path('Contents/Helpers/notes-adhoc')

libproc = ctypes.CDLL('/usr/lib/libproc.dylib')


libc = ctypes.CDLL(None)


def executable_of(pid):
    """Where the process's executable is, or where it was started from once that file
    has been deleted or replaced under it."""
    buffer = ctypes.create_string_buffer(8192)
    length = libproc.proc_pidpath(pid, buffer, len(buffer))
    if length <= 0:
        size = ctypes.c_size_t(len(buffer))
        name = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
        if libc.sysctl(name, 3, buffer, ctypes.byref(size), None, 0) != 0:
            return ''
        # The argument count, then the path given to exec.
        path = buffer.raw[4:size.value].split(b'\0', 1)[0]
    else:
        path = buffer.raw[:length]
    return unicodedata.normalize('NFC', path.decode(errors='replace'))


def processes_under(folder):
    """The ids and executables of the processes started from inside `folder`."""
    count = libproc.proc_listallpids(None, 0)
    pids = (ctypes.c_int * (count * 2))()
    count = libproc.proc_listallpids(pids, ctypes.sizeof(pids))
    prefix = unicodedata.normalize('NFC', f'{folder}/')
    found = ((pid, executable_of(pid)) for pid in pids[:count] if pid > 0)
    return [(pid, path) for pid, path in found if path.startswith(prefix)]


def wait_until(what, predicate, timeout=20):
    """The predicate's value once it is truthy. It is asked before the deadline is."""
    deadline = time.monotonic() + timeout
    while True:
        value = predicate()
        if value:
            return value
        expect(time.monotonic() < deadline, f'timed out waiting for {what}')
        time.sleep(0.05)


class Lane:
    def __init__(self, name, work):
        self.name = name
        self.folder = work / f'lane-{name}'
        self.app = self.folder / 'Notes für später' / 'Notes.app'
        self.app_identifier = f'com.example.notes-process-test-{name}.app'
        self.tool_identifier = f'com.example.notes-process-test-{name}.cli'

    @property
    def tool(self):
        return self.app / TOOL

    # Building

    def install(self, built, products, signer, rogues=False):
        """A copy of the built app under this lane's identity."""
        shutil.rmtree(self.folder, ignore_errors=True)
        clone(built, self.app.parent)
        remove_debug_runpaths(self.app, products)
        self.set_info('CFBundleIdentifier', self.app_identifier)
        if rogues:
            shutil.copy(self.app / TOOL, self.app / WRONG_ID_TOOL)
            shutil.copy(self.app / TOOL, self.app / ADHOC_TOOL)
        self.seal(self.app, signer)

    def seal(self, app, signer):
        self.group = f'{signer.team}.NotesPT-{self.name}'
        entitlements = self.folder / 'lane.entitlements'
        entitlements.write_bytes(plistlib.dumps({
            'com.apple.security.app-sandbox': True,
            'com.apple.security.application-groups': [self.group],
        }))
        signer.sign(app / LIBRARY)
        if (app / WRONG_ID_TOOL).exists():
            signer.sign(app / WRONG_ID_TOOL, '--identifier', f'{self.tool_identifier}.other',
                        '--entitlements', entitlements)
        if (app / ADHOC_TOOL).exists():
            # No entitlements, so that it inherits the sandbox of whoever starts it,
            # and no hardened runtime, so that it may load our library.
            must('/usr/bin/codesign', '--force', '--sign', '-', app / ADHOC_TOOL)
        signer.sign(app / TOOL, '--identifier', self.tool_identifier, '--entitlements', entitlements)
        signer.sign(app, '--identifier', self.app_identifier, '--entitlements', entitlements)

    def set_info(self, key, value, app=None):
        path = (app or self.app) / 'Contents/Info.plist'
        info = plistlib.loads(path.read_bytes())
        info[key] = value
        path.write_bytes(plistlib.dumps(info))

    # The tool

    def notes(self, *arguments, tool=None, timeout=PATIENCE, startup=None, cwd=None):
        environment = dict(os.environ)
        if startup:
            environment['NOTES_TEST_STARTUP_TIMEOUT'] = str(startup)
        return run(tool or self.tool, *arguments, timeout=timeout, env=environment, cwd=cwd)

    def spawn(self, *arguments, tool=None, startup=None, **options):
        environment = dict(os.environ)
        if startup:
            environment['NOTES_TEST_STARTUP_TIMEOUT'] = str(startup)
        options.setdefault('stdin', subprocess.PIPE)
        options.setdefault('stdout', subprocess.PIPE)
        options.setdefault('stderr', subprocess.PIPE)
        return Child([str(tool or self.tool), *map(str, arguments)], env=environment, **options)

    def succeed(self, *arguments, **options):
        result = self.notes(*arguments, **options)
        expect(result.returncode == 0, f'notes {" ".join(arguments)} failed ({result.returncode}): {result.stderr}')
        return result.stdout

    def fail_with(self, status, code, *arguments, **options):
        """Runs the tool and expects it to fail with this exit status and error code."""
        result = self.notes(*arguments, **options)
        expect(result.returncode == status and f'[{code}]' in result.stderr,
               f'notes {" ".join(arguments)[:80]}: expected {status} [{code}], got {result.returncode}: '
               f'{result.stderr[:400]}{result.stdout[:400]}')
        return result

    def titles(self, **options):
        return [note['title'] for note in json.loads(self.succeed('list', '--json', **options))]

    # The files in the App Group

    def test(self, *arguments):
        return self.succeed('test', *arguments)

    def endpoint(self):
        return json.loads(self.test('endpoint'))

    def events(self):
        return self.test('events').splitlines()

    def count(self, text):
        return sum(text in line for line in self.events())

    def wait_for_event(self, text, at_least=1, timeout=20):
        wait_until(f'the app to record “{text}”', lambda: self.count(text) >= at_least, timeout)

    def configure(self, *lines):
        """How the app behaves from its next start on."""
        self.test('config', *lines)

    def control(self, *words, pid=None):
        """Tells the running app to do something now, and waits until it has."""
        command = f'obeyed {" ".join(words)}'
        before = self.count(command)
        self.test('control', *words)
        os.kill(pid or self.pid(), signal.SIGUSR1)
        self.wait_for_event(command, before + 1)

    # The app

    def pids(self):
        """Running copies of the app itself, wherever in the lane's folder they are."""
        return [pid for pid, path in processes_under(self.folder) if path.endswith(f'/{APP_BINARY}')]

    def pid(self):
        pids = self.pids()
        expect(len(pids) == 1, f'expected one running app, found {len(pids)}')
        return pids[0]

    def open_app(self, app=None):
        """As the Dock would, without bringing it to the front."""
        launches = self.count('launch pid=')
        must('/usr/bin/open', '-g', '-n', app or self.app)
        self.wait_for_event('launch pid=', launches + 1)

    def stop_processes(self):
        """Ends everything that was started from this lane's folder."""
        for pid, _ in processes_under(self.folder):
            try:
                os.kill(pid, signal.SIGCONT)
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        wait_until('the lane\'s processes to end', lambda: not processes_under(self.folder))

    def reset(self):
        """No process, no leftover of an earlier check."""
        self.stop_processes()
        self.test('reset')

    def start(self, *config):
        """A freshly started app in the background, as the tool starts it."""
        self.reset()
        self.configure(*config)
        self.succeed('list')

    # Handing a socket around

    def take_socket(self, command):
        """Has the tool make a socket (`give-connection`, `give-listener`) and returns it."""
        ours, theirs = socket.socketpair()
        with ours, theirs:
            child = subprocess.Popen(
                ['/bin/sh', '-c', f'exec "$0" test {command} 3>&{theirs.fileno()}', str(self.tool)],
                pass_fds=[theirs.fileno()], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            _, errors = child.communicate(timeout=PATIENCE)
            expect(child.returncode == 0, f'the tool could not {command}: {errors}')
            ours.settimeout(PATIENCE)
            _, descriptors, _, _ = socket.recv_fds(ours, 1, 1)
        expect(len(descriptors) == 1, f'no socket came back from {command}')
        return socket.socket(fileno=descriptors[0])


class Child(subprocess.Popen):
    """A tool that runs while the test goes on. Its output is collected as it comes."""

    def __init__(self, command, **options):
        super().__init__(command, **options)
        self.lines = {'stdout': [], 'stderr': []}
        self.readers = []
        for name in self.lines:
            stream = getattr(self, name)
            if stream:
                reader = threading.Thread(target=self.read, args=(name, stream), daemon=True)
                reader.start()
                self.readers.append(reader)

    def read(self, name, stream):
        for line in iter(stream.readline, b''):
            self.lines[name].append(line.decode(errors='replace').rstrip('\n'))

    def text(self, name):
        return '\n'.join(self.lines[name])

    def wait_for_line(self, name, text, timeout=20):
        wait_until(f'“{text}” from the tool ({self.text("stderr")[-300:]})',
                   lambda: any(text in line for line in self.lines[name]), timeout)

    def result(self, timeout=PATIENCE):
        """The exit status, once the tool has ended and all it said has arrived."""
        status = self.wait(timeout=timeout)
        for reader in self.readers:
            reader.join(timeout=5)
        return status

    def release(self):
        """For the test commands that stay until their input ends."""
        if self.stdin and not self.stdin.closed:
            self.stdin.close()
        return self.result()


# What is on the screen

# Prints every window on screen, a line of JSON each time it looks. Owner, size and
# opacity can be read without any permission; titles and contents cannot, and are
# not needed.
WINDOW_LIST = '''
ObjC.import('CoreGraphics')
ObjC.import('Foundation')
const output = $.NSFileHandle.fileHandleWithStandardOutput
while (true) {
    const list = ObjC.deepUnwrap(ObjC.castRefToObject(
        $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID)))
    const windows = list.map(w => [w.kCGWindowNumber, w.kCGWindowOwnerPID, w.kCGWindowOwnerName, w.kCGWindowAlpha])
    output.writeData($(JSON.stringify(windows) + '\\n').dataUsingEncoding($.NSUTF8StringEncoding))
    delay(0.2)
}
'''

# The system processes that show alerts, permission prompts and crash reports.
ALERT_OWNERS = {'CoreServicesUIAgent', 'UserNotificationCenter', 'SecurityAgent', 'Problem Reporter'}


class Screen:
    """Watches the screen for the whole run: nothing of the test may show."""

    def __init__(self, work):
        self.work = work
        self.windows = []
        self.alerts = set()
        self.seen = set()  # windows of test processes: (pid, executable, opacity)
        self.looks = 0
        self.known = None
        self.process = subprocess.Popen(['/usr/bin/osascript', '-l', 'JavaScript', '-e', WINDOW_LIST],
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        threading.Thread(target=self.watch, daemon=True).start()
        wait_until('the list of windows on screen', lambda: self.looks, PATIENCE)

    def watch(self):
        for line in self.process.stdout:
            windows = json.loads(line)
            alerts = {(number, owner) for number, _, owner, _ in windows if owner in ALERT_OWNERS}
            if self.known is None:
                self.known = alerts  # what was on screen before the test
            self.alerts |= alerts - self.known
            for number, pid, _, alpha in windows:
                path = executable_of(pid)
                if path.startswith(f'{self.work}/'):
                    self.seen.add((pid, path, alpha))
            self.windows = windows
            self.looks += 1

    def windows_of(self, pid):
        """The opacity of each window the process has on screen, looked at from now on."""
        looks = self.looks
        wait_until('a fresh list of windows', lambda: self.looks > looks + 1)
        return [alpha for _, owner, _, alpha in self.windows if owner == pid]

    def stop(self):
        self.process.kill()
        self.process.wait()
