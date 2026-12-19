#!/usr/bin/env python3
"""Which parts of an iOS app a change touches, so a test run checks only those.

Used by the plan job of "Test ios 16, 17, 18, 26, 27". It finds the last run
of the workflow that passed on every iOS version (and was not limited to fewer
versions or run without the crawl) whose commit is an ancestor of this one,
lists what changed since, and works out from the app's own source code
(source_map.py) which tabs, launch variants and walk tests can show it:

- a Swift change: the declarations its changed lines are in, then the tabs
  whose screens reach them. Code the app runs outside the tabs (launch,
  sign-in, the session, shared models) or code no tab reaches means a full
  run; blank and comment-only lines change nothing;
- an image or colour in an asset catalog: the code that names it;
- the app's own walk (CrashWalkTests.swift): the walk only;
- an app extension (widget…): build and launch only;
- project settings, Info.plist, strings, packages, the test tools: full;
- docs, other workflows, other apps in the repository: nothing.

Nothing has to be written per app. .github/ios-test-areas.json, if there is
one, can still add "ignore" patterns or force tabs for files ("areas").
Every earlier change was tested by the run that passed, so nothing between
them is skipped.

Environment: GH_TOKEN, REPO, WORKFLOW (file name), RUN_ID, SCOPE (full or
changes), AREAS (optional map), CRAWL_MINUTES, PER_TAB_MINUTES (default 8),
PER_VARIANT_MINUTES (default 3), SUMMARY. Writes key=value lines for
$GITHUB_OUTPUT on stdout and a Markdown summary to the file named by SUMMARY.
"""
import fnmatch
import json
import os
import re
import subprocess
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from source_map import SourceMap  # noqa: E402

REQUIRED = ('Walk iOS 27', 'Walk iOS 26', 'Walk iOS 18', 'Walk iOS 17')


def api(path):
    request = urllib.request.Request(
        'https://api.github.com/' + path,
        headers={'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
                 'Accept': 'application/vnd.github+json'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def git(*args):
    return subprocess.run(['git', *args], capture_output=True, text=True, encoding='utf-8', errors='replace')


def complete(run):
    """Passed on every iOS version, with the crawl, in its latest attempt."""
    name = run.get('display_title') or ''
    if 'không dò' in name or name.startswith('Tự chạy lại'):
        return False
    jobs = api(f"repos/{os.environ['REPO']}/actions/runs/{run['id']}/jobs?per_page=100")['jobs']
    passed = {job['name'] for job in jobs if job.get('conclusion') == 'success'}
    return all(n in passed for n in REQUIRED) and any(n.startswith('iOS 16 launch check') for n in passed)


def find_base():
    repo, workflow = os.environ['REPO'], os.environ['WORKFLOW']
    runs = api(f'repos/{repo}/actions/workflows/{workflow}/runs?status=success&per_page=40')['workflow_runs']
    for run in runs:
        if str(run['id']) == os.environ.get('RUN_ID'):
            continue
        sha = run['head_sha']
        if git('merge-base', '--is-ancestor', sha, 'HEAD').returncode != 0:
            continue
        if complete(run):
            return sha, run
    return None, None


def matches(path, patterns):
    return any(path == p or (p.endswith('/') and path.startswith(p)) or fnmatch.fnmatch(path, p)
               for p in patterns)


def project_dir():
    """The folder of the shallowest .xcodeproj (as the build detects it)."""
    best = None
    for top, dirs, _ in os.walk('.'):
        dirs[:] = [d for d in dirs if d not in ('Pods', 'node_modules', 'build', 'DerivedData', '.build',
                                                'Carthage', '.git', '.autocrawl')]
        for d in list(dirs):
            if d.endswith('.xcodeproj'):
                path = os.path.normpath(top).replace('\\', '/')
                if best is None or path.count('/') < best.count('/'):
                    best = path
                dirs.remove(d)
    return '' if best in (None, '.') else best + '/'


def changed_lines(base, path):
    out = git('diff', '-U0', base, 'HEAD', '--', path).stdout
    lines = []
    for h in re.finditer(r'^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@', out, re.M):
        start, count = int(h.group(1)), int(h.group(2) or 1)
        lines += list(range(start, start + max(count, 1)))
    return lines


def walk_tests(smap):
    """The app's own walk: test name -> launch arguments it uses ([] = none)."""
    tests = {}
    for path, (raw, _, _) in smap.files.items():
        if not path.endswith('CrashWalkTests.swift'):
            continue
        text = '\n'.join(raw)
        starts = [(m.start(), m.group(1)) for m in re.finditer(r'func\s+(test\w+)\s*\(', text)]
        for i, (pos, name) in enumerate(starts):
            body = text[pos:starts[i + 1][0] if i + 1 < len(starts) else len(text)]
            launched = ' '.join(re.findall(r'launchArguments\s*\+?=\s*\[([^\]]*)\]', body))
            tests[name] = re.findall(r'"(-[A-Za-z][\w-]{3,})"', launched)
    return tests


def main():
    notes = []
    crawl = int(os.environ.get('CRAWL_MINUTES') or '30')
    per_tab = int(os.environ.get('PER_TAB_MINUTES') or '8')
    per_variant = int(os.environ.get('PER_VARIANT_MINUTES') or '3')
    pdir = project_dir()
    smap = SourceMap(pdir or '.')
    variants = ['\u00a0'.join(v) for v in smap.variants]   # args joined by a no-break space
    all_variants = '|'.join(v.replace('\u00a0', ' ') for v in variants)
    full_out = {'run': 'true', 'macs': 'test', 'tabs': '', 'walk_tests': '', 'crawl_minutes': str(crawl),
                'variants': all_variants}
    tabs_found = ', '.join(smap.tabs) or '(không thấy tab nào: dò từ màn hình đầu)'
    notes.append(f"Đọc mã nguồn `{pdir or './'}`: tab {tabs_found}; "
                 f"{len(smap.variants)} chế độ mở thử (launch argument) để dò thêm.")
    out = None

    if os.environ.get('SCOPE') == 'full':
        out = full_out
        notes.append('Chạy **toàn bộ** (đã chọn).')
    else:
        try:
            base, run = find_base()
        except Exception as error:  # the API is down: test everything
            base, run = None, None
            notes.append(f'Không đọc được các lượt chạy trước ({error}).')
        if base is None:
            out = full_out
            notes.append('Chưa có lượt nào đạt trên mọi đời iOS trước commit này: chạy **toàn bộ**.')
    if out is None:
        area_file = os.environ.get('AREAS', '')
        areas = json.load(open(area_file, encoding='utf-8')) if area_file and os.path.exists(area_file) else {}
        changed = [f for f in git('diff', '--name-only', base, 'HEAD').stdout.splitlines() if f]
        notes.append(f"So với lượt đạt gần nhất [#{run['run_number']}]({run['html_url']}) "
                     f"(commit `{base[:7]}`): {len(changed)} tệp thay đổi.")
        workflow = '.github/workflows/' + os.environ.get('WORKFLOW', '')
        tests = walk_tests(smap)
        full, reasons, tabs, hit_variants, walk, build = False, [], set(), set(), set(), False

        def affect(path, nodes):
            nonlocal full
            nodes = set(nodes)
            if not nodes:
                notes.append(f'- `{path}` → chỉ đổi chú thích / dòng trống')
                return
            shared = sorted(n for n in nodes if n in smap.shell)
            if shared:
                full = True
                reasons.append(f'`{path}` ({", ".join(shared[:3])}) dùng chung cho cả app')
                return
            t = {title for title, reach in smap.reach.items() if smap.touches(nodes, reach)}
            v = {variants[i] for i, var in enumerate(smap.variants) if smap.touches(nodes, smap.variant_reach(var))}
            if not t and not v:
                full = True
                reasons.append(f'`{path}` ({", ".join(sorted(nodes)[:3])}) không thấy tab nào dùng')
                return
            tabs.update(t)
            hit_variants.update(v)
            shown = ', '.join(sorted(t)) + (f' + {len(v)} chế độ mở thử' if v else '')
            notes.append(f'- `{path}` → {shown}')

        for path in changed:
            rel = path[len(pdir):] if pdir and path.startswith(pdir) else None
            name = os.path.basename(path)
            forced = [a for a in areas.get('areas', []) if matches(path, a.get('files', []))]
            if matches(path, areas.get('ignore', [])):
                continue
            if forced:
                for area in forced:
                    tabs.update(area.get('tabs', []))
                    walk.update(area.get('walk', []))
                notes.append(f"- `{path}` → {', '.join(a.get('name', '') for a in forced)} (theo ios-test-areas.json)")
                continue
            if path.startswith('tools/ios-auto-crawl/') or path == workflow:
                full = True
                reasons.append(f'công cụ kiểm thử thay đổi (`{path}`)')
            elif name.lower().endswith(('.md', '.txt')) or name in ('LICENSE', '.gitignore', '.gitattributes') \
                    or path.startswith('.github/') or (rel is None and name not in (
                        'Podfile', 'Podfile.lock', 'Package.swift', 'Package.resolved', 'Cartfile', 'Cartfile.resolved')):
                continue    # not part of the app
            elif rel is None:
                full = True
                reasons.append(f'`{path}` (thư viện) thay đổi')
            elif smap.is_test(rel):
                if name == 'CrashWalkTests.swift':
                    walk.add('*')
                    notes.append(f'- `{path}` → kịch bản cố định')
            elif smap.is_extension(rel):
                build = True
                notes.append(f'- `{path}` → tiện ích mở rộng (widget…): chỉ build và mở app')
            elif name.endswith('.swift'):
                if not os.path.exists(path):
                    full = True
                    reasons.append(f'`{path}` bị xóa')
                else:
                    affect(path, smap.nodes_at(rel, changed_lines(base, path)))
            elif '.xcassets/' in path:
                asset = re.search(r'([^/]+)\.(?:imageset|colorset|symbolset|dataset)/', path)
                if name == 'Contents.json' and not asset or re.search(r'/AppIcon[^/]*\.appiconset/', path):
                    continue
                nodes = smap.nodes_using_string(asset.group(1)) if asset else set()
                if not nodes:
                    full = True
                    reasons.append(f'`{path}` (ảnh / màu không rõ nơi dùng)')
                else:
                    affect(path, nodes or {'?'})
            elif name.endswith(('.xcprivacy',)):
                continue
            else:
                full = True
                reasons.append(f'`{path}` (cấu hình, chuỗi hoặc tài nguyên của app)')

        if full:
            out = full_out
            notes.append('Chạy **toàn bộ**: ' + '; '.join(reasons[:8]) + '.')
        elif not tabs and not hit_variants and not walk and not build:
            out = {'run': 'false', 'macs': 'none', 'tabs': '-', 'walk_tests': 'none', 'crawl_minutes': '0', 'variants': ''}
            notes.append('Không có thay đổi nào ảnh hưởng tới app iOS: **không cần chạy**.')
        elif not tabs and not hit_variants and not walk:
            out = {'run': 'true', 'macs': 'build', 'tabs': '-', 'walk_tests': 'none', 'crawl_minutes': '0', 'variants': ''}
            notes.append('Chỉ **build và mở app** (iOS 16) vì chỉ đổi tiện ích mở rộng.')
        else:
            # The walk: its plain tests when a tab is touched, a preview test
            # when its launch arguments are.
            if '*' not in walk and tests:
                touched_args = {a for v in hit_variants for a in v.split('\u00a0')}
                for test, args in tests.items():
                    if (not args and tabs) or (args and set(args) & touched_args):
                        walk.add(test)
            minutes = min(crawl, per_tab * len(tabs) + per_variant * len(hit_variants)) if (tabs or hit_variants) else 0
            out = {
                'run': 'true', 'macs': 'test',
                'tabs': '|'.join(sorted(tabs)) if tabs else '-',
                'walk_tests': 'none' if not walk else ('' if '*' in walk else ','.join(sorted(walk))),
                'crawl_minutes': str(minutes),
                'variants': '|'.join(v.replace('\u00a0', ' ') for v in sorted(hit_variants)),
            }
            notes.append(f"Chỉ kiểm tra: tab **{', '.join(sorted(tabs)) or '(không)'}**"
                         f"{f', {len(hit_variants)} chế độ mở thử' if hit_variants else ''}, "
                         f"kịch bản **{'toàn bộ' if '*' in walk else (', '.join(sorted(walk)) or '(không chạy)')}**, "
                         f"{minutes} phút dò mỗi lượt sáng / tối.")

    for key, value in out.items():
        print(f'{key}={value}')
    summary = os.environ.get('SUMMARY')
    if summary:
        with open(summary, 'a', encoding='utf-8') as handle:
            handle.write('### Phạm vi kiểm tra\n\n' + '\n'.join(notes) + '\n\n')
    print('\n'.join(notes), file=sys.stderr)


if __name__ == '__main__':
    main()
