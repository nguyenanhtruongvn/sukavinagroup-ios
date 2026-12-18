#!/usr/bin/env python3
"""Reads an iOS app's Swift source to learn, with no per-app file to write:

- its tabs: the title of each tab and the views it opens (SwiftUI `.tabItem`
  and `Tab("…")`, UIKit `tabBarItem` / tab pages built with a `title:`);
- which tabs each top-level declaration can show: a graph of every type,
  function and global the app declares, and the names each one uses;
- the code every tab can reach, and the code the app shell reaches outside
  the tabs (sign-in, the tab container, the session…), which every tab uses;
- the launch arguments the app checks (debug previews such as
  `-UITestOnlineMeetingPreview`) and the combinations its UI tests launch
  with, so the crawl can open those screens too.

It is a static, conservative reading: a name that appears in a declaration
counts as a use, so it finds more links than there are, never fewer for
code it can parse. Used by scope.py (which tabs a change touches) and by the
workflow (the launch variants to crawl).

    python3 source_map.py <project dir>     prints what it found
"""
import json
import os
import re
import sys

SKIP_DIRS = {'Pods', 'Carthage', '.build', 'build', 'DerivedData', 'node_modules', '.git', '.autocrawl'}
DECL = re.compile(
    r'^\s*(?:@[\w.]+(?:\([^)]*\))?\s+)*'
    r'(?:(?:public|private|fileprivate|internal|open|final|static|nonisolated|indirect|override|'
    r'convenience|required|lazy|weak|unowned|dynamic|package)\s+)*'
    r'(struct|class|enum|protocol|actor|extension|func|let|var|typealias|macro)\s+([A-Za-z_][\w.]*)')
MEMBER = re.compile(r'\b(?:func|var|let|case|static\s+func|static\s+var|static\s+let)\s+([A-Za-z_]\w*)')
WORD = re.compile(r'[A-Za-z_]\w*')
ARG = re.compile(r'^-[A-Za-z][\w-]{3,}$')


def scan(code):
    """Comments and string literals removed (newlines kept), plus every
    string literal as (line, text)."""
    out, strings = [], []
    i, n, line = 0, len(code), 1
    while i < n:
        c = code[i]
        if code.startswith('//', i):
            j = code.find('\n', i)
            i = n if j < 0 else j
            continue
        if code.startswith('/*', i):
            depth, j = 1, i + 2
            while j < n and depth:
                if code.startswith('/*', j):
                    depth, j = depth + 1, j + 2
                elif code.startswith('*/', j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            nl = code.count('\n', i, j)
            out.append('\n' * nl)
            line += nl
            i = j
            continue
        if c == '"':
            triple = code.startswith('"""', i)
            j = i + (3 if triple else 1)
            text = []
            while j < n:
                if code[j] == '\\':
                    text.append(code[j:j + 2])
                    j += 2
                    continue
                if triple and code.startswith('"""', j):
                    j += 3
                    break
                if not triple and code[j] == '"':
                    j += 1
                    break
                if not triple and code[j] == '\n':
                    break
                text.append(code[j])
                j += 1
            literal = ''.join(text)
            strings.append((line, literal))
            nl = literal.count('\n')
            out.append('""' + '\n' * nl)
            line += nl
            i = j
            continue
        if c == '\n':
            line += 1
        out.append(c)
        i += 1
    return ''.join(out), strings


class Node:
    def __init__(self, name, path, start, owner=None):
        self.name, self.path, self.start, self.end, self.owner = name, path, start, start, owner
        self.text = []        # (line, debug) of the code it holds


TYPE_KINDS = ('struct', 'class', 'enum', 'actor', 'protocol')


class SourceMap:
    def __init__(self, root):
        self.root = root
        self.files = {}       # path -> (raw lines, stripped lines, strings)
        self.nodes = {}       # name -> [Node] (a type's extensions add more)
        self.spans = {}       # path -> [Node] in file order, members after their type
        self.extension_dirs = []
        self._read()
        self._graph()
        self.tabs = self._tabs()
        self.shell = self._shell()
        self.reach = {title: self._closure(roots, debug=True) for title, roots in self.tabs.items()}
        self.args, self.variants = self._launch_variants()

    # ---------- reading ----------

    def _swift_files(self):
        for top, dirs, names in os.walk(self.root):
            dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not d.endswith(('.xcodeproj', '.xcworkspace'))]
            if 'Info.plist' in names:
                try:
                    if 'NSExtension' in open(os.path.join(top, 'Info.plist'), encoding='utf-8', errors='ignore').read():
                        self.extension_dirs.append(os.path.relpath(top, self.root).replace('\\', '/') + '/')
                except OSError:
                    pass
            for name in names:
                if name.endswith('.swift'):
                    yield os.path.relpath(os.path.join(top, name), self.root).replace('\\', '/')

    def is_test(self, path):
        parts = path.split('/')
        return any(p.endswith(('Tests', 'Test')) for p in parts[:-1]) or path.endswith('Tests.swift')

    def is_extension(self, path):
        return any(path.startswith(d) for d in self.extension_dirs)

    def _read(self):
        for path in self._swift_files():
            raw = open(os.path.join(self.root, path), encoding='utf-8', errors='ignore').read()
            stripped, strings = scan(raw)
            self.files[path] = (raw.split('\n'), stripped.split('\n'), strings)

    # ---------- the graph ----------

    def _add(self, node):
        self.nodes.setdefault(node.name, []).append(node)
        self.spans.setdefault(node.path, []).append(node)
        return node

    def _graph(self):
        # Pass 1: declarations, by brace depth. Depth 0 opens a top-level
        # declaration; inside a type (or an extension of one), depth 1 opens
        # a member ("Type.member"). #if DEBUG lines are kept apart: preview
        # hooks there must not tie every screen to every other.
        tops = []
        for path, (_, lines, _) in self.files.items():
            if self.is_test(path) or self.is_extension(path):
                continue
            depth, top, member, opened, member_opened, debug = 0, None, None, False, False, []
            for number, text in enumerate(lines, 1):
                stripped = text.strip()
                if stripped.startswith('#if'):
                    debug.append('DEBUG' in stripped and '!' not in stripped)
                elif stripped.startswith('#else') and debug:
                    debug[-1] = False
                elif stripped.startswith('#endif') and debug:
                    debug.pop()
                in_debug = any(debug)
                before = depth
                match = DECL.match(text)
                if before == 0:
                    if match:
                        top = (match.group(1), match.group(2).split('.')[0], number, path, [])
                        tops.append(top)
                        opened, member = False, None
                    elif top is not None and opened:
                        top = None
                elif before == 1 and top is not None and top[0] in TYPE_KINDS + ('extension',):
                    m = DECL.match(text) or re.match(r'^\s*(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:\w+\s+)*(init|subscript|deinit|case)\b\s*(\w*)', text)
                    if m:
                        kind, name = m.group(1), m.group(2) or m.group(1)
                        if kind in ('init', 'subscript', 'deinit'):
                            name = kind
                        member = [name.split('.')[0], number, number, [], kind]
                        top[4].append(member)
                        member_opened = False
                    elif member is not None and member_opened:
                        member = None
                depth = max(0, depth + text.count('{') - text.count('}'))
                if top is None:
                    continue
                if member is not None and before >= 1:
                    member[2] = number
                    member[3].append((text, in_debug))
                    if '{' in text:
                        member_opened = True
                    if (member_opened and depth <= 1) or (not member_opened and depth <= 1 and '{' not in text and before == 1):
                        member = None
                else:
                    top[4].append(('__line__', number, text, in_debug))
                if '{' in text:
                    opened = True
                if opened and depth == 0:
                    top = (*top[:2], top[2], path, top[4])
                    top = None
                elif not opened and before == 0 and top[0] in ('let', 'var', 'typealias') and '{' not in text:
                    top = None

        # Pass 2: nodes.
        self.types = {t[1] for t in tops if t[0] in TYPE_KINDS}
        for kind, name, start, path, body in tops:
            own = [b for b in body if isinstance(b, tuple) and b and b[0] == '__line__']
            members = [b for b in body if isinstance(b, list)]
            end = max([b[1] for b in own] + [m[2] for m in members] + [start])
            if kind in TYPE_KINDS or (kind == 'extension' and name in self.types):
                node = self._add(Node(name, path, start))
                node.end = end
                node.text = [(t, d) for _, _, t, d in own]
                node.kind = 'type'
                for mname, mstart, mend, mtext, mkind in members:
                    mnode = self._add(Node(name + '.' + mname, path, mstart, owner=name))
                    mnode.end, mnode.text, mnode.kind, mnode.member_kind = mend, mtext, 'member', mkind
            elif kind == 'extension':
                # An extension of a system type (View, Color, Date…): each
                # member is a global the app calls by name.
                header = self._add(Node(name + '@' + path, path, start))
                header.end, header.text, header.kind = end, [(t, d) for _, _, t, d in own], 'global'
                for mname, mstart, mend, mtext, _ in members:
                    mnode = self._add(Node(mname, path, mstart))
                    mnode.end, mnode.text, mnode.kind = mend, mtext, 'global'
            else:
                node = self._add(Node(name, path, start))
                node.end, node.text, node.kind = end, [(t, d) for _, _, t, d in own], 'global'

        # Pass 3: edges. A type named on its own (a view put on screen, a
        # store held) links to what always runs: its own lines, stored and
        # computed properties, `body`, initialisers and lifecycle methods.
        # `Type.member` links to that member; `x.member` and `.member` to
        # every app member of that name (the receiver's type is unknown); a
        # bare name inside a type to its own member; other bare names to
        # globals. A called method is reached only through such a call.
        qualified = re.compile(r'\b([A-Z]\w*)\.([A-Za-z_]\w*)')
        dotted = re.compile(r'(?<![A-Za-z0-9_])\.\s*([a-z_]\w*)|(?<=[\w)\]?!])\.([a-z_]\w*)')
        by_member = {}
        for name in self.nodes:
            if '.' in name:
                by_member.setdefault(name.split('.', 1)[1], set()).add(name)
        always = {'body', 'init', 'deinit', 'loadView', 'viewDidLoad', 'viewWillAppear', 'viewDidAppear',
                  'viewWillLayoutSubviews', 'viewDidLayoutSubviews', 'layoutSubviews', 'draw', 'awakeFromNib',
                  'makeUIView', 'updateUIView', 'makeUIViewController', 'updateUIViewController', 'makeCoordinator',
                  'makeBody', 'traitCollectionDidChange', 'viewWillTransition', 'sizeThatFits', 'intrinsicContentSize'}
        # The type of each property, so `store.submit()` in a view links to
        # the store's `submit` only.
        prop_type = {}
        decl_type = re.compile(r'\b(?:var|let)\s+(\w+)\s*(?::\s*\[?\s*([A-Z]\w*)|=\s*([A-Z]\w*)\s*[(.])')
        for name, nodes in self.nodes.items():
            if '.' in name and nodes[0].kind == 'member':
                owner = nodes[0].owner
                for text, _ in nodes[0].text[:2]:
                    m = decl_type.search(text)
                    if m and (m.group(2) or m.group(3)) in self.types:
                        prop_type.setdefault(owner, {})[m.group(1)] = m.group(2) or m.group(3)
                        break
        receiver = re.compile(r'\b([a-z_]\w*)\??\.([a-z_]\w*)')
        self.edges, self.debug_edges = {}, {}
        for name, nodes in self.nodes.items():
            normal, debug = set(), set()
            for node in nodes:
                owner = node.owner or (name if node.kind == 'type' else None)
                # Locals and parameters with a known type: `x: Store`, `let x = Store(`.
                local = dict(prop_type.get(owner, {}))
                for text, _ in node.text:
                    for v, t1, t2 in re.findall(r'\b(\w+)\s*(?::\s*\[?\s*([A-Z]\w*)|=\s*([A-Z]\w*)\s*[(.])', text):
                        if (t1 or t2) in self.types:
                            local[v] = t1 or t2
                for text, in_debug in node.text:
                    target = debug if in_debug else normal
                    words = WORD.findall(text)
                    pairs = qualified.findall(text)
                    whole = {w for w in words if w in self.types}
                    for t, m in pairs:
                        if t in self.types and (t + '.' + m) in self.nodes:
                            target.add(t + '.' + m)
                            if words.count(t) <= sum(1 for a, _ in pairs if a == t):
                                whole.discard(t)
                    target.update(whole)
                    typed = set()
                    for r, m in receiver.findall(text):
                        t = owner if r == 'self' else local.get(r)
                        if t:
                            typed.add(m)
                            if (t + '.' + m) in self.nodes:
                                target.add(t + '.' + m)
                    for a, b in dotted.findall(text):
                        m = a or b
                        # Unknown receiver: only a compound name (`meetingGuestLink`,
                        # not `leading` or `alert`, which SwiftUI has too) that one
                        # app type has.
                        if (m not in typed and m not in always and len(by_member.get(m, ())) == 1
                                and re.search(r'[a-z][A-Z]', m)):
                            target.update(by_member[m])
                    for w in words:
                        if owner and (owner + '.' + w) in self.nodes:
                            target.add(owner + '.' + w)
                        elif w in self.nodes and w not in self.types and self.nodes[w][0].kind == 'global':
                            target.add(w)
            if nodes and nodes[0].kind == 'type':
                for member in by_member.values():
                    for m in member:
                        if m.startswith(name + '.'):
                            n = self.nodes[m][0]
                            if n.member_kind in ('var', 'let', 'case', 'init', 'deinit', 'subscript') or m.split('.', 1)[1] in always:
                                normal.add(m)
            normal.discard(name)
            self.edges[name] = normal
            self.debug_edges[name] = debug - normal
        self.declared = self.types

    def _closure(self, roots, debug=False, stop=frozenset()):
        seen, todo = set(), [r for r in roots if r in self.edges]
        while todo:
            node = todo.pop()
            if node in seen:
                continue
            seen.add(node)
            if node in stop and node not in roots:
                continue
            todo.extend(self.edges.get(node, ()))
            if debug:
                todo.extend(self.debug_edges.get(node, ()))
        return seen

    # ---------- tabs ----------

    def _types_in(self, text):
        return [w for w in WORD.findall(text) if w[:1].isupper() and w in self.types]

    def owner_at(self, path, number):
        """The innermost node holding this line, or None."""
        best = None
        for node in self.spans.get(path, []):
            if node.start <= number <= node.end and (best is None or node.end - node.start <= best.end - best.start):
                best = node
        return best

    def _tabs(self):
        tabs = {}

        def add(title, roots, owner):
            roots = [r for r in roots if r != owner]
            if title and roots:
                tabs.setdefault(title, set()).update(roots)

        # UIKit helpers that build a tab page from a `title:` parameter.
        helpers = set()
        for path, (raw, lines, _) in self.files.items():
            text = '\n'.join(lines)
            for m in re.finditer(r'func\s+(\w+)\s*\(([^)]*)\)[^{]*\{', text):
                body = text[m.end():m.end() + 600]
                if re.search(r'\btitle\b', m.group(2)) and re.search(r'UITabBarItem\(\s*title:\s*title\b|tabBarItem\.title\s*=\s*title\b', body):
                    helpers.add(m.group(1))

        for path, (raw, lines, strings) in self.files.items():
            if self.is_test(path) or self.is_extension(path):
                continue
            by_line = {}
            for number, text in strings:
                by_line.setdefault(number, []).append(text)
            for i, text in enumerate(lines):
                number = i + 1
                owner_node = self.owner_at(path, number)
                owner = owner_node.name.split('.')[0] if owner_node else None
                if '.tabItem' in text:
                    # SwiftUI: SomeView(...) <newline> .tabItem { Label("Title", ...) }
                    title = next(iter(by_line.get(number, []) + by_line.get(number + 1, [])), '')
                    indent = len(text) - len(text.lstrip())
                    for back in range(i - 1, max(-1, i - 12), -1):
                        line = lines[back]
                        stripped = line.strip()
                        if stripped and not stripped.startswith('.') and len(line) - len(line.lstrip()) <= indent:
                            add(title, self._types_in(line), owner)
                            break
                elif re.search(r'\bTab\s*\(\s*""', text):
                    # SwiftUI (iOS 18): Tab("Title", systemImage: …) { SomeView() }
                    span, depth = [], 0
                    for line in lines[i:i + 12]:
                        span.append(line)
                        depth += line.count('{') - line.count('}')
                        if '{' in ''.join(span) and depth <= 0:
                            break
                    add(next(iter(by_line.get(number, [])), ''), self._types_in(' '.join(span)), owner)
                elif re.search(r'UITabBarItem\(\s*title:\s*""', text) or (
                        helpers and re.search(r'\b(%s)\s*\(\s*title:\s*""' % '|'.join(map(re.escape, helpers)), text)):
                    # UIKit: a tab page with a title and the screen it shows.
                    title = next(iter(by_line.get(number, [])), '')
                    span = [text]
                    for line in lines[i + 1:i + 8]:
                        if re.search(r'\btitle:\s*""', line):
                            break
                        span.append(line)
                    receiver = re.match(r'\s*(\w+)\.tabBarItem\s*=', text)
                    if receiver:
                        # vc.tabBarItem = UITabBarItem(title: …): the screen is what vc was made from.
                        roots = []
                        for line in reversed(lines[max(0, i - 15):i]):
                            if re.search(r'\b(?:let|var)\s+%s\b' % receiver.group(1), line):
                                roots = self._types_in(line)
                                break
                    else:
                        roots = self._types_in(' '.join(span))
                    add(title, roots, owner)
        return {title: sorted(roots) for title, roots in tabs.items()}

    def _shell(self):
        """What the app runs outside its tabs: launch, sign-in, the tab
        container, the session. A change there can show on every tab."""
        roots = set()
        for path in self.spans:
            raw = '\n'.join(self.files[path][0])
            if re.search(r'@main\b|@UIApplicationMain\b|UIApplicationMain\(|UIApplicationDelegate|UIWindowSceneDelegate', raw):
                roots.update(n.name for n in self.spans[path] if n.kind == 'type')
        tab_roots = {r for rs in self.tabs.values() for r in rs}
        return self._closure(roots, debug=False, stop=tab_roots) - tab_roots

    # ---------- launch arguments ----------

    def _launch_variants(self):
        args = {}   # arg -> {'value': bool, 'roots': set}
        for path, (raw, lines, strings) in self.files.items():
            if self.is_test(path):
                continue
            for number, text in strings:
                if not ARG.match(text):
                    continue
                line = raw[number - 1] if number - 1 < len(raw) else ''
                if 'argument' not in line.lower() and 'CommandLine' not in line:
                    continue
                entry = args.setdefault(text, {'value': False, 'roots': set()})
                if 'firstIndex' in line or 'index(of' in line:
                    entry['value'] = True
                # What the check opens: the calls in the next lines.
                block = ' '.join(lines[number - 1:number + 6])
                found = set()
                for t, m in re.findall(r'\b([A-Z]\w*)\.([A-Za-z_]\w*)', block):
                    if (t + '.' + m) in self.nodes:
                        found.add(t + '.' + m)
                for m in re.findall(r'\.([a-z_]\w*)\s*\(', block):
                    found.update(n for n in self.nodes if n.endswith('.' + m) and 'ForUITests' in m or n.endswith('.' + m) and len(m) > 12)
                if not found:
                    owner = self.owner_at(path, number)
                    if owner:
                        found.add(owner.name)
                entry['roots'] |= found
        combos = []
        for path, (raw, _, _) in self.files.items():
            if not self.is_test(path):
                continue
            for match in re.finditer(r'launchArguments\s*\+?=\s*\[([^\]]*)\]', '\n'.join(raw)):
                items = [i.strip() for i in match.group(1).split(',') if i.strip()]
                combo, k = [], 0
                while k < len(items):
                    item = items[k]
                    literal = item[1:-1] if item.startswith('"') and item.endswith('"') else None
                    if literal in args:
                        if args[literal]['value']:
                            nxt = items[k + 1] if k + 1 < len(items) else ''
                            if nxt.startswith('"'):
                                combo += [literal, nxt[1:-1]]
                            k += 2
                            continue
                        combo.append(literal)
                    k += 1
                if combo and combo not in combos:
                    combos.append(combo)
        variants = list(combos)
        for arg, entry in sorted(args.items()):
            if not entry['value'] and not any(arg in c for c in combos):
                variants.append([arg])
        return args, variants

    def variant_reach(self, variant):
        roots = set()
        for arg in variant:
            roots |= self.args.get(arg, {}).get('roots', set())
        return self._closure(roots, debug=True)

    # ---------- changes ----------

    def nodes_at(self, path, line_numbers):
        """Nodes holding these lines of a file (every node of the file when a
        line is outside all of them: imports, file-level code)."""
        found = set()
        stripped = self.files.get(path, ([], [], []))[1]
        for number in line_numbers:
            if 0 < number <= len(stripped) and not stripped[number - 1].strip():
                continue    # a blank or comment-only line changes nothing
            node = self.owner_at(path, number)
            if node is None:
                return {n.name for n in self.spans.get(path, [])}
            found.add(node.name)
        return found

    def nodes_using_string(self, name):
        found = set()
        for path, (raw, lines, strings) in self.files.items():
            if self.is_test(path):
                continue
            for number, text in strings:
                if text == name:
                    found |= self.nodes_at(path, [number])
        return found

    def touches(self, changed, reach):
        """A changed node shows in `reach` if it, or (for a type's own lines)
        any of its members, is there."""
        for node in changed:
            if node in reach:
                return True
            if '.' not in node and any(r.startswith(node + '.') for r in reach):
                return True
        return False

    def summary(self):
        return {
            'tabs': self.tabs,
            'nodes': len(self.edges),
            'shell': len(self.shell),
            'reach': {t: len(r) for t, r in self.reach.items()},
            'extension_dirs': self.extension_dirs,
            'variants': [' '.join(v) for v in self.variants],
            'value_arguments': sorted(a for a, e in self.args.items() if e['value']),
        }


if __name__ == '__main__':
    print(json.dumps(SourceMap(sys.argv[1] if len(sys.argv) > 1 else '.').summary(), ensure_ascii=False, indent=1))
