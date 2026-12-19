#!/usr/bin/env python3
"""The few settings the crawl cannot read from the source, asked only once.

Kept in .github/ios-autotest.json in the app's repository:

    {"forbidden": ["Món chay", "Tăng ca"], "no_login": false}

- forbidden: labels the crawl must never tap because they change data in
  this app although they do not look like it ("Món chay" orders a meal).
  Words such as Gửi, Xóa, Lưu, Đăng xuất are never tapped anyway.
- no_login: true when the app has no sign-in at all.

The first run has no file: the run form's "Nút cấm bấm" box must be filled
then (a "-" means none). The answer is saved to the file (a commit on the
branch) and used by every later run, so it is never asked again; filling the
box again replaces it. The test account is not stored here (the repository
may be public): it lives in the secrets TEST_LOGIN_USER and
TEST_LOGIN_PASSWORD, and the crawl asks for them only if the app shows a
sign-in form without them.

Environment: CONFIG (file), INPUT_FORBIDDEN (run form), VAR_FORBIDDEN (an
older repository variable CRAWL_FORBIDDEN, taken over once), HAS_LOGIN
("yes" when the secrets are set), PROJECT (app source folder, for
suggestions), BRANCH, SUMMARY. Prints forbidden=… and no_login=… for
$GITHUB_OUTPUT.
"""
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def split(text):
    return [w.strip() for w in re.split(r'[|\n]', text or '') if w.strip()]


def suggestions():
    """Button titles in the source, as a starting point for the list."""
    try:
        from source_map import SourceMap
        smap = SourceMap(os.environ.get('PROJECT') or '.')
    except Exception:
        return []
    found = []
    for path, (raw, _, strings) in smap.files.items():
        if smap.is_test(path):
            continue
        for number, text in strings:
            line = raw[number - 1] if number - 1 < len(raw) else ''
            if re.search(r'\bButton\s*\(\s*"|setTitle\s*\(\s*"|\.title\s*=\s*"|UIAction\s*\(\s*title:\s*"', line) \
                    and 1 < len(text) <= 30 and '\\(' not in text and text not in found \
                    and not re.fullmatch(r'[a-z0-9._]+', text):
                found.append(text)
    return found[:80]


def main():
    path = os.environ.get('CONFIG', '.github/ios-autotest.json')
    summary = os.environ.get('SUMMARY')
    config = {}
    if os.path.exists(path):
        try:
            config = json.load(open(path, encoding='utf-8'))
        except ValueError:
            config = {}
    changed = False
    typed = (os.environ.get('INPUT_FORBIDDEN') or '').strip()
    if typed:
        words = [] if typed == '-' else split(typed)
        if config.get('forbidden') != words:
            config['forbidden'], changed = words, True
    elif 'forbidden' not in config and os.environ.get('VAR_FORBIDDEN'):
        config['forbidden'], changed = split(os.environ['VAR_FORBIDDEN']), True

    notes = []
    if 'forbidden' not in config:
        found = suggestions()
        message = ('Lần chạy đầu: điền ô **Nút cấm bấm** khi bấm Run workflow — các nút trong app này làm thay đổi '
                   'dữ liệu mà tên không nói rõ (ví dụ chọn món, đăng ký), ngăn cách bằng `|`; ghi `-` nếu không có. '
                   'Các nút như Gửi, Xóa, Lưu, Xác nhận, Đăng xuất đã luôn được bỏ qua. Chỉ hỏi một lần: '
                   'câu trả lời được lưu vào `' + path + '`.')
        notes.append('### Cần trả lời một lần\n\n' + message)
        if found:
            notes.append('Các nút đọc được trong mã nguồn (chọn những nút đổi dữ liệu):\n\n`' + ' | '.join(found) + '`')
        print('::error title=Cần trả lời một lần::' + message.replace('**', '').replace('`', ''), file=sys.stderr)
        if summary:
            open(summary, 'a', encoding='utf-8').write('\n\n'.join(notes) + '\n\n')
        sys.exit(1)

    if changed:
        text = json.dumps(config, ensure_ascii=False, indent=2) + '\n'
        os.makedirs(os.path.dirname(path) or '.', exist_ok=True)
        open(path, 'w', encoding='utf-8').write(text)
        branch = os.environ.get('BRANCH', '')
        steps = [
            ['git', 'config', 'user.name', 'github-actions[bot]'],
            ['git', 'config', 'user.email', '41898282+github-actions[bot]@users.noreply.github.com'],
            ['git', 'add', path],
            ['git', 'commit', '-m', 'Lưu cấu hình kiểm thử iOS (nút cấm bấm)'],
            ['git', 'push', 'origin', 'HEAD:refs/heads/' + branch],
        ]
        ok = bool(branch) and all(subprocess.run(s, capture_output=True).returncode == 0 for s in steps)
        if ok:
            notes.append(f'Đã lưu câu trả lời vào `{path}` (nhánh `{branch}`); các lần sau không hỏi lại.')
        else:
            notes.append(f'Không lưu được `{path}` lên nhánh (nhánh được bảo vệ?). Tạo tệp đó với nội dung:\n\n'
                         f'```json\n{text}```')
    if os.environ.get('HAS_LOGIN') != 'yes' and not config.get('no_login'):
        notes.append('Chưa có tài khoản đăng nhập thử. Nếu app cần đăng nhập, thêm 2 secrets `TEST_LOGIN_USER` và '
                     '`TEST_LOGIN_PASSWORD` (một lần); nếu không cần thì để trống.')
    if summary and notes:
        open(summary, 'a', encoding='utf-8').write('### Cấu hình kiểm thử\n\n' + '\n\n'.join(notes) + '\n\n')
    print('forbidden=' + '|'.join(config.get('forbidden', [])))
    print('no_login=' + ('true' if config.get('no_login') else 'false'))


if __name__ == '__main__':
    main()
