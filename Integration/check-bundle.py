#!/usr/bin/env python3
"""Check how a built app carries TrimlyCLIKit.

The app and the command-line tool inside it must each link the framework
directly and load the one copy in Contents/Frameworks. This reads the bundle
and its signatures. It starts nothing and changes nothing.

Exit status: 0 all checks passed, 1 at least one failed, 2 could not check.
"""
import argparse
import os
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys

LIBRARY = 'TrimlyCLIKit'
# What every symbol of the Swift module starts with.
MODULE_PREFIX = f'_$s{len(LIBRARY)}{LIBRARY}'
SYSTEM = ('/usr/lib/', '/System/')
# Xcode adds $(BUILT_PRODUCTS_DIR)/PackageFrameworks to the runpaths of a Debug
# build that links a dynamic package product. A Release build does not get it.
XCODE_DEBUG_RUNPATH = 'PackageFrameworks'

MH_EXECUTE, MH_DYLIB = 2, 6
LC_LOAD_DYLIB, LC_ID_DYLIB, LC_UUID = 0xC, 0xD, 0x1B
LC_LOAD_WEAK_DYLIB, LC_RPATH, LC_REEXPORT_DYLIB = 0x80000018, 0x8000001C, 0x8000001F
ARCHITECTURES = {0x01000007: 'x86_64', 0x0100000C: 'arm64'}


class CannotCheck(Exception):
    pass


class Slice:
    """The load commands of one architecture that say what is loaded from where."""

    def __init__(self, data, offset):
        magic, cpu, subtype, self.type, count = struct.unpack_from('<5I', data, offset)
        self.architecture = ARCHITECTURES.get(cpu, hex(cpu))
        if self.architecture == 'arm64' and subtype & 0xFF == 2:
            self.architecture = 'arm64e'
        self.install_name = self.uuid = None
        self.loads, self.weak_loads, self.runpaths = [], [], []
        position = offset + (32 if magic == 0xFEEDFACF else 28)
        for _ in range(count):
            command, size = struct.unpack_from('<2I', data, position)
            body = data[position:position + size]
            if command == LC_UUID:
                self.uuid = body[8:24]
            elif command == LC_ID_DYLIB:
                self.install_name = self.text(body)
            elif command in (LC_LOAD_DYLIB, LC_REEXPORT_DYLIB):
                self.loads.append(self.text(body))
            elif command == LC_LOAD_WEAK_DYLIB:
                self.weak_loads.append(self.text(body))
            elif command == LC_RPATH:
                self.runpaths.append(self.text(body))
            position += size

    @staticmethod
    def text(body):
        start, = struct.unpack_from('<I', body, 8)
        return body[start:].split(b'\0', 1)[0].decode()


def read_slices(path):
    """The slices of a Mach-O file, or nothing for any other file."""
    with open(path, 'rb') as file:
        magic = file.read(4)
        if magic in (b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe'):
            return [Slice(magic + file.read(), 0)]
        if magic not in (b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf'):
            return []
        data = magic + file.read()
    count, = struct.unpack_from('>I', data, 4)
    if count > 16:  # A Java class file has the same magic, and its version here.
        return []
    wide = magic == b'\xca\xfe\xba\xbf'
    entry = '>2I2Q2I' if wide else '>5I'
    offsets = [struct.unpack_from(entry, data, 8 + i * struct.calcsize(entry))[2] for i in range(count)]
    return [Slice(data, offset) for offset in offsets
            if data[offset:offset + 4] in (b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe')]


def run(*command):
    return subprocess.run([str(part) for part in command], capture_output=True, text=True, errors='replace')


def symbols(path, *options):
    result = run('/usr/bin/nm', '-arch', 'all', '-j', *options, path)
    if result.returncode != 0:
        raise CannotCheck(f'nm {path}: {result.stderr.strip()}')
    return {line for line in result.stdout.splitlines() if line.startswith(MODULE_PREFIX)}


class BundleCheck:
    def __init__(self, app, app_binary, tool, link_maps, debug_build, sandboxed):
        self.app = app
        self.team = None
        self.app_binary = app_binary
        self.tool = tool
        self.link_maps = link_maps
        self.debug_build = debug_build
        self.sandboxed = sandboxed
        self.framework = app / 'Contents/Frameworks' / f'{LIBRARY}.framework'
        self.failed = False
        self.problems = []

    def name(self, path):
        if path == self.app:
            return self.app.name
        return str(path.relative_to(self.app)) if self.app in path.parents else str(path)

    def fail(self, message):
        if message not in self.problems:
            self.problems.append(message)

    def report(self, check, passed):
        """Print the outcome of one check: its problems, or what held."""
        for problem in self.problems:
            print(f'FAIL  {check:<13} {problem}')
        if not self.problems:
            print(f'ok    {check:<13} {passed}')
        self.failed = self.failed or bool(self.problems)
        self.problems = []

    def run(self):
        # Past the version symlinks of the framework.
        self.library = (self.framework / LIBRARY).resolve()
        self.library_slices = read_slices(self.library) if self.library.is_file() else []
        if any(s.type != MH_DYLIB for s in self.library_slices) or not self.library_slices:
            # Nothing below can be told without it.
            self.fail(f'{self.name(self.framework / LIBRARY)} is '
                      + ('not a dynamic library' if self.library.exists() else 'missing'))
            self.report('library', '')
            return
        self.executables = {path: read_slices(path) for path in (self.app_binary, self.tool)}
        for path, slices in self.executables.items():
            if not slices:
                raise CannotCheck(f'{self.name(path)} is not a Mach-O file')

        self.check_library()
        self.check_linkage()
        self.check_slices()
        self.check_contents()
        if self.link_maps:
            self.check_link_maps()
        self.check_runpaths()
        self.check_signatures()
        self.check_entitlements()

    def check_library(self):
        if self.app not in self.library.parents:
            self.fail(f'{self.name(self.framework / LIBRARY)} leads out of the app, to {self.library}')
        self.install_names = {s.install_name for s in self.library_slices}
        for install_name in self.install_names:
            # The part behind @rpath has to lead from Contents/Frameworks to this file.
            prefix, _, rest = (install_name or '').partition('/')
            if prefix != '@rpath' or not same_file(self.app / 'Contents/Frameworks' / rest, self.library):
                self.fail(f'its install name {install_name} does not lead to {self.name(self.library)}')
        self.report('library', f'{self.name(self.library)} is a dynamic library, {", ".join(map(str, self.install_names))}')

    def check_linkage(self):
        for path, slices in self.executables.items():
            for s in slices:
                where = f'{self.name(path)} ({s.architecture})'
                own = [load for load in s.loads + s.weak_loads if LIBRARY in Path(load).name]
                if not own:
                    debug_dylib = path.with_name(path.name + '.debug.dylib')
                    hint = (f'. Its code is in {debug_dylib.name}: build with ENABLE_DEBUG_DYLIB=NO, '
                            f'or pass that file as --app-binary') if debug_dylib.exists() else ''
                    self.fail(f'{where} has no load command for {LIBRARY}{hint}')
                for load in own:
                    if load not in self.install_names:
                        self.fail(f'{where} loads {load}, which is not the install name of the library')
                    if load in s.weak_loads:
                        self.fail(f'{where} links {LIBRARY} weakly')
        for path, slices in self.linked_files():
            for load in {load for s in slices for load in s.loads + s.weak_loads}:
                if not load.startswith(('@',) + SYSTEM):
                    self.fail(f'{self.name(path)} loads {load}, a path of the build machine')
        self.report('linkage', 'app and tool each load the library by its install name')

    def check_slices(self):
        library = {s.architecture for s in self.library_slices}
        app, tool = ({s.architecture for s in slices} for slices in self.executables.values())
        if app != tool:
            self.fail(f'the app has {listed(app)}, the tool {listed(tool)}')
        for path, own in ((self.app_binary, app), (self.tool, tool)):
            if own - library:
                self.fail(f'{self.name(path)} has {listed(own - library)}, the library only {listed(library)}')
        extra = library - app - tool
        self.report('slices', f'{listed(app)}' + (f' (the library also has {listed(extra)})' if extra else ''))

    def check_contents(self):
        """Every other Mach-O file of the bundle: not a copy, and no part of one."""
        uuids = {s.uuid for s in self.library_slices} - {None}
        others = []
        for folder, _, files in os.walk(self.app):
            for file in files:
                path = Path(folder, file)
                if path.is_symlink() or not path.is_file() or path == self.library:
                    continue
                slices = read_slices(path)
                if not slices:
                    continue
                named = [path.name] + [Path(s.install_name).name for s in slices if s.install_name]
                if any(s.uuid in uuids for s in slices):
                    self.fail(f'{self.name(path)} is another copy of the library (same UUID)')
                elif any(s.type == MH_DYLIB for s in slices) and \
                        any(name in (LIBRARY, f'lib{LIBRARY}.dylib') for name in named):
                    self.fail(f'{self.name(path)} is another copy of the library (same name)')
                else:
                    others.append(path)
        self.report('copies', 'the bundle holds one copy of the library')

        exported = symbols(self.library, '-g', '-U')
        if not exported:
            raise CannotCheck(f'{self.name(self.library)} exports no symbol of the module {LIBRARY}')
        for path in others:
            # A client defines helpers of its own for library types, under names
            # with the same prefix. The library does not export those.
            merged = symbols(path, '-U') & exported
            if merged:
                self.fail(f'{self.name(path)} contains library code: {len(merged)} of its symbols, '
                          f'such as {min(merged)}')
        for path in self.executables:
            # Outlives stripping, unlike the names of merged symbols.
            if not symbols(path, '-u'):
                self.fail(f'{self.name(path)} takes no symbol from the library')
        self.report('symbols', 'library code is only in the library')

    def check_link_maps(self):
        for path in self.link_maps:
            objects = path.read_text(errors='replace').partition('# Object files:')[2].partition('# Sections:')[0]
            if not objects:
                raise CannotCheck(f'{path} is not a link map')
            for line in objects.splitlines():
                if re.search(rf'\b(lib)?{LIBRARY}\.(o|a)\b', line) or f'/{LIBRARY}.build/' in line:
                    self.fail(f'{path.name}: linked from {line.partition("] ")[2]}')
        self.report('link maps', f'no object file of the library in {len(self.link_maps)} link maps')

    def check_runpaths(self):
        for path, slices in self.linked_files():
            for runpath in {runpath for s in slices for runpath in s.runpaths}:
                if in_bundle_or_system(runpath):
                    continue
                from_xcode = Path(runpath).name == XCODE_DEBUG_RUNPATH
                if not (from_xcode and self.debug_build):
                    self.fail(f'{self.name(path)} has the runpath {runpath}, a path of the build machine'
                              + (' (Xcode adds it to Debug builds; see --debug-build)' if from_xcode else ''))
        for path, slices in self.executables.items():
            for s in slices:
                for load in set(s.loads + s.weak_loads) & {n for n in self.install_names if n and n.startswith('@rpath/')}:
                    found = self.resolve(path, s.runpaths, load)
                    where = f'{self.name(path)} ({s.architecture})'
                    if found is None:
                        self.fail(f'{where} does not find the library; its runpaths: {listed(s.runpaths) or "none"}')
                    elif not same_file(found, self.library):
                        self.fail(f'{where} finds {self.name(found)} first')
        self.report('runpaths', f'app and tool find {self.name(self.framework)}')

    def resolve(self, path, runpaths, load):
        """The file dyld takes on a machine that is not the build machine."""
        for runpath in filter(in_bundle_or_system, runpaths):
            # The same folder for both: the executable is the image that loads.
            folder = re.sub('^@(executable|loader)_path', lambda _: str(path.parent), runpath)
            candidate = Path(folder, load[len('@rpath/'):])
            if candidate.is_file():
                return candidate.resolve()
        return None

    def check_signatures(self):
        teams = {}
        for path, options in ((self.framework, []), (self.tool, []), (self.app, ['--deep'])):
            result = run('/usr/bin/codesign', '--verify', '--strict', *options, path)
            if result.returncode != 0:
                reason = result.stderr.strip().splitlines()[0].replace(f'{path}: ', '')
                self.fail(f'{self.name(path)}: {reason}')
            details = run('/usr/bin/codesign', '-d', '--verbose=2', path).stderr
            team = re.search(r'^TeamIdentifier=(.+)$', details, re.M)
            teams[path] = team[1] if team and team[1] != 'not set' else None
            if teams[path] is None:
                self.fail(f'{self.name(path)} is not signed by a team')
            flags = re.search(r'flags=\w+\(([^)]*)\)', details)
            if path != self.framework and 'runtime' not in (flags[1].split(',') if flags else []):
                self.fail(f'{self.name(path)} has no hardened runtime, so it would load a copy signed by anybody')
        self.team = teams[self.app]
        for path, team in teams.items():
            if team and self.team and team != self.team:
                self.fail(f'{self.name(path)} is signed by {team}, the app by {self.team}')
        self.report('signatures', 'framework, tool and app are valid and from one team')

    def check_entitlements(self):
        groups = {}
        for path in (self.app, self.tool):
            raw = subprocess.run(['/usr/bin/codesign', '-d', '--entitlements', '-', '--xml', str(path)],
                                 capture_output=True).stdout
            own = plistlib.loads(raw) if raw else {}
            if self.sandboxed and own.get('com.apple.security.app-sandbox') is not True:
                self.fail(f'{self.name(path)} is not sandboxed (--no-sandbox if that is intended)')
            groups[path] = set(own.get('com.apple.security.application-groups', []))
            refused = ['cs.disable-library-validation', 'cs.allow-dyld-environment-variables']
            if not self.debug_build:
                refused.append('get-task-allow')
            for key in refused:
                if own.get(f'com.apple.security.{key}'):
                    self.fail(f'{self.name(path)} has com.apple.security.{key}')
        shared = {group for group in set.intersection(*groups.values())
                  if self.team and group.startswith(f'{self.team}.')}
        if not shared:
            self.fail('app and tool share no App Group whose name starts with their Team ID')
        self.report('entitlements', f'shared App Group {listed(shared)}')

    def linked_files(self):
        return [*self.executables.items(), (self.library, self.library_slices)]


def in_bundle_or_system(runpath):
    return runpath.startswith(('@executable_path', '@loader_path') + SYSTEM)


def same_file(one, other):
    return one.is_file() and other.is_file() and os.path.samefile(one, other)


def listed(items):
    return ', '.join(sorted(items))


def only_tool(app):
    helpers = app / 'Contents/Helpers'
    found = [path for path in sorted(helpers.iterdir()) if path.is_file() and not path.is_symlink()
             and any(s.type == MH_EXECUTE for s in read_slices(path))] if helpers.is_dir() else []
    if len(found) != 1:
        raise CannotCheck(f'{len(found)} executables in Contents/Helpers; name the tool with --tool')
    return found[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('app', type=Path, metavar='App.app')
    parser.add_argument('--app-binary', metavar='PATH',
                        help='inside the app; default: the CFBundleExecutable of its Info.plist')
    parser.add_argument('--tool', metavar='PATH',
                        help='inside the app; default: the only executable in Contents/Helpers')
    parser.add_argument('--link-map', type=Path, action='append', default=[], metavar='FILE',
                        help='a link map of the app or the tool (LD_GENERATE_MAP_FILE=YES); may be repeated. '
                             'Shows merged library code even in a stripped executable')
    parser.add_argument('--debug-build', action='store_true',
                        help='accept what Xcode puts into Debug builds only: the PackageFrameworks runpath '
                             'and get-task-allow')
    parser.add_argument('--no-sandbox', action='store_true', help='app and tool are not sandboxed, on purpose')
    arguments = parser.parse_args()
    try:
        app = arguments.app.resolve()
        if not (app / 'Contents/Info.plist').is_file():
            raise CannotCheck(f'{app} is not a macOS app')
        info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
        app_binary = app / (arguments.app_binary or f'Contents/MacOS/{info.get("CFBundleExecutable")}')
        tool = app / arguments.tool if arguments.tool else only_tool(app)
        for path in [app_binary, tool, *arguments.link_map]:
            if not path.is_file():
                raise CannotCheck(f'{path} does not exist')
        check = BundleCheck(app, app_binary, tool, arguments.link_map, arguments.debug_build,
                            sandboxed=not arguments.no_sandbox)
        check.run()
    except CannotCheck as error:
        print(f'check-bundle: {error}', file=sys.stderr)
        return 2
    return 1 if check.failed else 0


if __name__ == '__main__':
    sys.exit(main())
