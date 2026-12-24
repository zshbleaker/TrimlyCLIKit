#!/usr/bin/env python3
"""Build the Notes example and prove that its app and its tool load one TrimlyCLIKit.

Builds Debug into build/packaging, checks the bundle, moves it, and asks the two
processes which library they loaded. Then breaks copies of the app one way at a
time and expects check-bundle.py to notice each.

Needs signing values, see README.md.
"""
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
NOTES = ROOT / 'Examples/Notes'
WORK = ROOT / 'build/packaging'
PRODUCTS = WORK / 'DerivedData/Build/Products/Debug'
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
    return subprocess.run([str(part) for part in command], capture_output=True, text=True, timeout=PATIENCE, **options)


def must(*command):
    result = run(*command)
    expect(result.returncode == 0, f'{" ".join(map(str, command))}\n{result.stdout}{result.stderr}')
    return result.stdout


# Building

def build():
    log = WORK / 'build.log'
    with open(log, 'w') as output:
        status = subprocess.run(
            ['/usr/bin/xcodebuild', '-project', NOTES / 'Notes.xcodeproj', '-scheme', 'Notes',
             '-configuration', 'Debug', '-destination', f'platform=macOS,arch={platform.machine()}',
             '-derivedDataPath', WORK / 'DerivedData', 'LD_GENERATE_MAP_FILE=YES', 'build'],
            stdout=output, stderr=subprocess.STDOUT).returncode
    lines = log.read_text(errors='replace').splitlines()
    # This tool runs for every target, and says so for each without App Intents.
    for line in {line for line in lines if 'warning: ' in line and 'appintentsmetadataprocessor' not in line}:
        print(f'note  {line}')
    if status != 0:
        print('\n'.join([line for line in lines if 'error: ' in line] or lines[-20:]))
        raise Failure(f'the build failed, see {log}')
    link_maps = sorted((WORK / 'DerivedData/Build/Intermediates.noindex/Notes.build').rglob('*-LinkMap-*.txt'))
    expect(len(link_maps) == 2, f'expected a link map of the app and one of the tool: {link_maps}')
    return PRODUCTS / 'Notes.app', link_maps


def check_bundle(app, *options):
    """The names of the checks that failed, and the whole output."""
    result = run(sys.executable, ROOT / 'Integration/check-bundle.py', app,
                 '--app-binary', APP_BINARY, '--tool', TOOL, *options)
    expect(result.returncode in (0, 1), f'check-bundle.py could not check {app}\n{result.stderr}')
    failed = {line[6:20].strip() for line in result.stdout.splitlines() if line.startswith('FAIL')}
    expect(bool(failed) == (result.returncode == 1), 'the exit status of check-bundle.py contradicts its output')
    return failed, result.stdout


def expect_failures(what, app, expected, *options):
    failed, output = check_bundle(app, *options)
    expect(failed == expected, f'{what}: expected {expected or "no failure"}, got {failed or "none"}\n{output}')
    print(f'ok    {what}: ' + (f'refused by {", ".join(sorted(failed))}' if failed else 'passes'))


# Running

def images_from(text, app, executable):
    report = json.loads(text)
    library = str((app / LIBRARY_BINARY).resolve())
    expect(report['executable'] == str((app / executable).resolve()), f'another executable answered: {report}')
    expect(report['library'] == library and report['images'] == [library],
           f'{executable} did not load exactly {library}: {report}')
    expect(report['answer'] == 'timeout', f'the call into the library went wrong: {report}')


def run_processes(app):
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    version = f'{info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]})\n'

    folder = fresh(WORK / 'bin')
    link = folder / 'notes'
    link.symlink_to(app / TOOL)
    in_path = dict(os.environ, PATH=f'{folder}:/usr/bin:/bin')
    for how, command, options in (
        ('by its real path', app / TOOL, {}),
        ('through a symbolic link', link, {'cwd': '/'}),
        ('by name, through a link in the PATH', '/usr/bin/env', {'env': in_path}),
    ):
        prefix = [command, 'notes'] if options.get('env') else [command]
        result = run(*prefix, 'debug-images', **options)
        expect(result.returncode == 0, f'the tool did not start {how}: {result.stderr}')
        images_from(result.stdout, app, TOOL)
        said = run(*prefix, '--version', **options).stdout
        expect(said == version, f'--version {how} says {said!r}, the app is {version!r}')
        print(f'ok    tool {how}: loads the library of its app, has the version of its app')

    images_from(must(app / APP_BINARY, '--debug-images'), app, APP_BINARY)
    print('ok    app started directly: loads the same file')

    # As from Finder. The app exits at once, sometimes before `open` finds it to
    # wait for, so wait for the output instead.
    output = folder / 'app.json'
    must('/usr/bin/open', '-n', '-g', '--stdout', output, app, '--args', '--debug-images')
    deadline = time.monotonic() + PATIENCE
    while not (output.is_file() and output.read_text().endswith('}\n')):
        expect(time.monotonic() < deadline, 'the app started by Launch Services wrote no report')
        time.sleep(0.05)
    images_from(output.read_text(), app, APP_BINARY)
    print('ok    app started by Launch Services: loads the same file')


def expect_no_start(app):
    result = run(app / TOOL, '--version')
    expect(result.returncode != 0 and 'Library not loaded: @rpath/TrimlyCLIKit' in result.stderr,
           f'the tool should not have started: {result.returncode} {result.stdout}{result.stderr}')
    print('ok      and dyld refuses to start the tool')


# Broken copies

class Signer:
    """Signs again what a fixture changed, with the certificate of the build."""

    def __init__(self, app):
        folder = fresh(WORK / 'signing')
        must('/usr/bin/codesign', '-d', f'--extract-certificates={folder}/certificate', app)
        # codesign names an identity by the SHA-1 of its certificate.
        self.identity = hashlib.sha1((folder / 'certificate0').read_bytes()).hexdigest()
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


def fresh(folder):
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    return folder


def copy(app, name):
    target = fresh(WORK / 'fixtures' / name) / app.name
    must('/bin/cp', '-Rc', app, target)
    return target


def edit(binary, *options):
    must('/usr/bin/install_name_tool', *options, binary)


def as_release_links_it(app, signer):
    """The app without what Xcode adds to a Debug build only: two runpaths in
    front of the project's own, and get-task-allow."""
    clean = copy(app, 'clean')
    build_folder = PRODUCTS / 'PackageFrameworks'
    for binary in (LIBRARY_BINARY, TOOL, APP_BINARY):
        edit(clean / binary, '-delete_rpath', '@loader_path', '-delete_rpath', build_folder)
    signer.seal(clean, LIBRARY, TOOL)
    return clean


def broken_copies(clean, signer):
    def fixture(what, change, expected, *options, starts=True):
        broken = copy(clean, what.replace(' ', '-'))
        change(broken)
        expect_failures(what, broken, expected, *options)
        if not starts:
            expect_no_start(broken)

    def missing_library(app):
        shutil.rmtree(app / LIBRARY)
        signer.seal(app)

    def static_library(app):
        must('/usr/bin/xcrun', 'libtool', '-static', '-o', app / LIBRARY_BINARY, PRODUCTS / 'TrimlyCLIKit.o')

    def framework_beside_the_tool(app):
        shutil.copytree(app / LIBRARY, app / 'Contents/Helpers' / LIBRARY.name, symlinks=True)
        signer.seal(app)

    def bare_library_beside_the_tool(app):
        bare = Path('Contents/Helpers/TrimlyCLIKit')
        shutil.copy(app / LIBRARY_BINARY, app / bare)
        signer.seal(app, bare)

    def renamed_library(app):
        renamed = Path('Contents/Frameworks/libSupport.dylib')
        shutil.copy(app / LIBRARY_BINARY, app / renamed)
        edit(app / renamed, '-id', f'@rpath/{renamed.name}')
        signer.seal(app, renamed)

    def library_code_in_another_library(app):
        merged = Path('Contents/Frameworks/libMerged.dylib')
        must('/usr/bin/xcrun', 'swiftc', '-emit-library', '-o', app / merged, PRODUCTS / 'TrimlyCLIKit.o',
             '-Xlinker', '-install_name', '-Xlinker', f'@rpath/{merged.name}', '-Xlinker', '-map', '-Xlinker', merged_map)
        signer.seal(app, merged)

    def broken_runpath(app):
        edit(app / TOOL, '-rpath', '@executable_path/../Frameworks', '@executable_path/Frameworks')
        signer.seal(app, TOOL)

    def runpath_of_the_build_machine(app):
        edit(app / APP_BINARY, '-add_rpath', PRODUCTS)
        signer.seal(app)

    def wrong_install_name(app):
        edit(app / LIBRARY_BINARY, '-id', '@rpath/TrimlyCLIKit.framework/TrimlyCLIKit.dylib')
        signer.seal(app, LIBRARY)

    def architecture_without_library(app):
        intel = WORK / 'fixtures/intel'
        source = intel.with_suffix('.c')
        source.write_text('int main(void) { return 0; }\n')
        must('/usr/bin/xcrun', 'clang', '-arch', 'x86_64', '-o', intel, source)
        must('/usr/bin/lipo', '-create', app / APP_BINARY, intel, '-output', app / APP_BINARY)
        signer.seal(app)

    def changed_after_signing(app):
        with open(app / LIBRARY / 'Versions/A/Resources/Info.plist', 'a') as file:
            file.write('\n')

    def library_without_a_team(app):
        must('/usr/bin/codesign', '--force', '--sign', '-', app / LIBRARY)
        signer.seal(app)

    def tool_without_hardened_runtime(app):
        signer.sign(app / TOOL, '--entitlements', signer.entitlements[TOOL], hardened=False)
        signer.seal(app)

    def tool_without_entitlements(app):
        signer.sign(app / TOOL)
        signer.seal(app)

    merged_map = WORK / 'fixtures/merged-LinkMap.txt'
    fixture('missing library', missing_library, {'library'}, starts=False)
    fixture('broken runpath', broken_runpath, {'runpaths'}, starts=False)
    fixture('static library', static_library, {'library'})
    fixture('framework beside the tool', framework_beside_the_tool, {'copies'})
    fixture('bare library beside the tool', bare_library_beside_the_tool, {'copies'})
    fixture('renamed library', renamed_library, {'copies'})
    fixture('library code in another library', library_code_in_another_library, {'symbols', 'link maps'},
            '--link-map', merged_map)
    fixture('runpath of the build machine', runpath_of_the_build_machine, {'runpaths'})
    fixture('wrong install name', wrong_install_name, {'library', 'linkage'})
    fixture('architecture without library', architecture_without_library, {'slices', 'linkage'})
    fixture('changed after signing', changed_after_signing, {'signatures'})
    fixture('library without a team', library_without_a_team, {'signatures'})
    fixture('tool without hardened runtime', tool_without_hardened_runtime, {'signatures'})
    fixture('tool without entitlements', tool_without_entitlements, {'entitlements'})


def main():
    if not (NOTES / 'Local.xcconfig').is_file():
        print(f'NOT RUN: no signing values. Copy {NOTES}/Local.xcconfig.example to Local.xcconfig and fill it in.')
        return 2
    try:
        fresh(WORK)
        built, link_maps = build()
        link_map_options = [option for path in link_maps for option in ('--link-map', path)]
        expect_failures('Debug build', built, set(), '--debug-build', *link_map_options)
        # A strict check must not take a Debug build for something to ship.
        expect_failures('Debug build, checked as a shipping build', built, {'runpaths', 'entitlements'})

        moved = fresh(WORK / 'moved' / 'Notes für später') / built.name
        built.rename(moved)
        # The library of the build folder is still there. Loading it instead of
        # the one in the bundle is a failure the processes would report.
        run_processes(moved)

        signer = Signer(moved)
        clean = as_release_links_it(moved, signer)
        expect_failures('without the Debug additions', clean, set())
        run_processes(clean)
        broken_copies(clean, signer)
    except (Failure, subprocess.TimeoutExpired) as error:
        print(f'FAIL  {error}')
        return 1
    shutil.rmtree(WORK / 'fixtures')
    print('ok    packaging')
    return 0


if __name__ == '__main__':
    sys.exit(main())
