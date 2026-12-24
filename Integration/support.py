"""What the integration scripts share: running commands, building Notes and
signing again what a script has changed.
"""
import hashlib
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
NOTES = ROOT / 'Examples/Notes'
LIBRARY = Path('Contents/Frameworks/TrimlyCLIKit.framework')
LIBRARY_BINARY = LIBRARY / 'Versions/A/TrimlyCLIKit'
APP_BINARY = Path('Contents/MacOS/Notes')
TOOL = Path('Contents/Helpers/notes')
# Detects a hang; no statement about speed.
PATIENCE = 60


class Failure(Exception):
    pass


def expect(condition, message):
    if not condition:
        raise Failure(message)


def run(*command, **options):
    options.setdefault('timeout', PATIENCE)
    return subprocess.run([str(part) for part in command], capture_output=True, text=True, **options)


def must(*command):
    result = run(*command)
    expect(result.returncode == 0, f'{" ".join(map(str, command))}\n{result.stdout}{result.stderr}')
    return result.stdout


def fresh(folder):
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    return folder


def clone(app, folder):
    """A copy of the app in `folder`, which is emptied first."""
    target = fresh(folder) / app.name
    must('/bin/cp', '-Rc', app, target)
    return target


def missing_signing_values():
    if (NOTES / 'Local.xcconfig').is_file():
        return False
    print(f'NOT RUN: no signing values. Copy {NOTES}/Local.xcconfig.example to Local.xcconfig and fill it in.')
    return True


def build(work, *settings):
    """Builds Notes (Debug) into `work` and returns the app and the build folder."""
    derived = work / 'DerivedData'
    log = work / 'build.log'
    with open(log, 'w') as output:
        status = subprocess.run(
            ['/usr/bin/xcodebuild', '-project', NOTES / 'Notes.xcodeproj', '-scheme', 'Notes',
             '-configuration', 'Debug', '-destination', f'platform=macOS,arch={platform.machine()}',
             '-derivedDataPath', derived, *settings, 'build'],
            stdout=output, stderr=subprocess.STDOUT).returncode
    lines = log.read_text(errors='replace').splitlines()
    # This tool runs for every target, and says so for each without App Intents.
    for line in {line for line in lines if 'warning: ' in line and 'appintentsmetadataprocessor' not in line}:
        print(f'note  {line}')
    if status != 0:
        print('\n'.join([line for line in lines if 'error: ' in line] or lines[-20:]))
        raise Failure(f'the build failed, see {log}')
    products = derived / 'Build/Products/Debug'
    return products / 'Notes.app', products


def edit(binary, *options):
    must('/usr/bin/install_name_tool', *options, binary)


def remove_debug_runpaths(app, products):
    """What Xcode adds to a Debug build only, in front of the project's own runpaths.
    Signatures are invalid afterwards."""
    for binary in (LIBRARY_BINARY, TOOL, APP_BINARY):
        edit(app / binary, '-delete_rpath', '@loader_path', '-delete_rpath', products / 'PackageFrameworks')


class Signer:
    """Signs again what a script changed, with the certificate of the build."""

    def __init__(self, app, folder):
        fresh(folder)
        must('/usr/bin/codesign', '-d', f'--extract-certificates={folder}/certificate', app)
        # codesign names an identity by the SHA-1 of its certificate.
        self.identity = hashlib.sha1((folder / 'certificate0').read_bytes()).hexdigest()
        details = run('/usr/bin/codesign', '-d', '--verbose=2', app).stderr
        team = re.search(r'^TeamIdentifier=(\S+)$', details, re.M)
        expect(team, 'the built app is not signed by a team')
        self.team = team[1]
        self.entitlements = {}
        for binary in (Path(), TOOL):
            values = plistlib.loads(must('/usr/bin/codesign', '-d', '--entitlements', '-', '--xml', app / binary).encode())
            # Only Debug builds have it.
            values.pop('com.apple.security.get-task-allow', None)
            self.entitlements[binary] = folder / f'{binary.name or "app"}.entitlements'
            self.entitlements[binary].write_bytes(plistlib.dumps(values))

    def sign(self, path, *options, hardened=True):
        must('/usr/bin/codesign', '--force', '--sign', self.identity, '--timestamp=none',
             *(['--options', 'runtime'] if hardened else []), *options, path)

    def seal(self, app, *parts):
        """Sign the given parts, then the app around them."""
        for part in parts:
            entitlements = self.entitlements.get(part)
            self.sign(app / part, *(['--entitlements', entitlements] if entitlements else []))
        self.sign(app, '--entitlements', self.entitlements[Path()])
