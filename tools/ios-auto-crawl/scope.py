#!/usr/bin/env python3
"""Which parts of an iOS app a change touches, so a test run checks only those.

Used by the plan job of "Test ios 16, 17, 18, 26, 27". It finds the last run
of the workflow that passed on every iOS version (and was not limited to fewer
versions or run without the crawl) whose commit is an ancestor of this one,
lists the files changed since, and maps them to tabs and walk tests with the
app's own map (.github/ios-test-areas.json, optional):

    {
      "ignore": ["README.md", "apps/web/"],          # never affect the app
      "areas": [
        {"name": "Đơn từ", "files": ["apps/ios/App/App/RequestViews.swift"],
         "tabs": ["Đơn từ", "Thông báo"], "walk": ["testOpenEveryScreenWithoutSending"]}
      ]
    }

A pattern is a path, a folder ending in "/", or a glob. A changed file that is
neither ignored nor in an area means a full run (shared code can break any
screen), and so does a missing base run or a missing map. Every earlier change
was tested by the run that passed, so nothing between them is skipped.

Environment: GH_TOKEN, REPO, WORKFLOW (file name), RUN_ID, SCOPE (full or
changes), AREAS (map path), CRAWL_MINUTES, PER_TAB_MINUTES (default 8).
Writes key=value lines for $GITHUB_OUTPUT on stdout and a Markdown summary
to the file named by SUMMARY.
"""
import fnmatch
import json
import os
import subprocess
import sys
import urllib.request

REQUIRED = ('Walk iOS 27', 'Walk iOS 26', 'Walk iOS 18', 'Walk iOS 17')


def api(path):
    request = urllib.request.Request(
        'https://api.github.com/' + path,
        headers={'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
                 'Accept': 'application/vnd.github+json'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def git(*args):
    return subprocess.run(['git', *args], capture_output=True, text=True)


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


def main():
    out, notes = {}, []
    crawl = os.environ.get('CRAWL_MINUTES') or '30'
    per_tab = int(os.environ.get('PER_TAB_MINUTES') or '8')
    full_out = {'run': 'true', 'tabs': '', 'walk_tests': '', 'crawl_minutes': crawl}

    if os.environ.get('SCOPE') == 'full':
        out = full_out
        notes.append('Chạy **toàn bộ** (đã chọn).')
    else:
        try:
            base, run = find_base()
        except Exception as error:  # the API is down: test everything
            base, run = None, None
            notes.append(f'Không đọc được các lượt chạy trước ({error}).')
        area_file = os.environ.get('AREAS', '')
        areas = json.load(open(area_file, encoding='utf-8')) if area_file and os.path.exists(area_file) else None
        if base is None:
            out = full_out
            notes.append('Chưa có lượt nào đạt trên mọi đời iOS trước commit này: chạy **toàn bộ**.')
        else:
            changed = [f for f in git('diff', '--name-only', base, 'HEAD').stdout.splitlines() if f]
            notes.append(f"So với lượt đạt gần nhất [#{run['run_number']}]({run['html_url']}) "
                         f"(commit `{base[:7]}`): {len(changed)} tệp thay đổi.")
            if areas is None:
                relevant = changed
                full = bool(changed)
                reasons = ['không có .github/ios-test-areas.json'] if changed else []
                tabs, walk = set(), set()
            else:
                relevant = [f for f in changed if not matches(f, areas.get('ignore', []))]
                full, reasons, tabs, walk = False, [], set(), set()
                for path in relevant:
                    hits = [a for a in areas.get('areas', []) if matches(path, a.get('files', []))]
                    if not hits:
                        full = True
                        reasons.append(f"`{path}` không thuộc riêng tab nào")
                        continue
                    for area in hits:
                        tabs |= set(area.get('tabs', []))
                        walk |= set(area.get('walk', []))
                        notes.append(f"- `{path}` → {area.get('name', ', '.join(area.get('tabs', [])))}")
            if not relevant:
                out = {'run': 'false', 'tabs': '', 'walk_tests': 'none', 'crawl_minutes': '0'}
                notes.append('Không có thay đổi nào ảnh hưởng tới app iOS: **không cần chạy**.')
            elif full:
                out = full_out
                notes.append('Chạy **toàn bộ**: ' + '; '.join(reasons[:8]) + '.')
            else:
                minutes = min(int(crawl), per_tab * len(tabs)) if tabs else 0
                out = {
                    'run': 'true',
                    'tabs': '|'.join(sorted(tabs)),
                    'walk_tests': 'none' if not walk else ('' if '*' in walk else ','.join(sorted(walk))),
                    'crawl_minutes': str(minutes),
                }
                notes.append(f"Chỉ kiểm tra: tab **{', '.join(sorted(tabs)) or '(không dò)'}**, "
                             f"kịch bản **{', '.join(sorted(walk)) or '(không chạy)'}**, "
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
