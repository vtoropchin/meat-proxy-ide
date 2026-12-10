#!/usr/bin/env python3
"""Синтетический «крупный» git-репозиторий для замера бюджета ресурсов (scripts/measure-budget.sh).

Детерминированно (фиксированный seed) создаёт репозиторий через `git fast-import`:
- рабочее дерево из N файлов (по умолчанию 50 000) в трёхуровневой иерархии папок,
  исходники нескольких языков, чтобы работала подсветка tree-sitter;
- историю из M коммитов (по умолчанию 30 000) с параллельными ветками и merge-коммитами:
  граф лога шириной до W дорожек (по умолчанию 12);
- незакоммиченную правку одного файла (для диффа рабочего дерева в панели коммита).

Использование: make-synthetic-repo.py <папка> [--files N] [--commits M] [--width W]
Папка не должна существовать. Выводит в stdout JSON с путями для смоук-замера.
"""

import argparse
import json
import os
import random
import subprocess
import sys

EXTENSIONS = [
    ("swift", "import Foundation\n\nstruct Item{n} {{\n    var id = {n}\n    func value() -> Int {{ id * 2 }}\n}}\n"),
    ("ts", "export function item{n}(x: number): number {{\n  return x * {n};\n}}\n"),
    ("py", "def item_{n}(x):\n    return x * {n}\n"),
    ("go", "package pkg\n\nfunc Item{n}(x int) int {{\n\treturn x * {n}\n}}\n"),
    ("md", "# Item {n}\n\nGenerated file number {n}.\n"),
    ("json", "{{\"item\": {n}, \"tags\": [\"a\", \"b\"]}}\n"),
]

# Файлы, которые смоук открывает в редакторе: крупнее остальных, чтобы подсветка и индекс строк
# работали на реальном объёме (≈ 2–3 тыс. строк).
BIG_FILES = [
    "Sources/App/Big0.swift",
    "Sources/App/Big1.swift",
    "web/src/big2.ts",
    "tools/big3.py",
    "docs/BIG4.md",
]


def big_content(index: int) -> bytes:
    lines = []
    for i in range(2500):
        if index == 0 or index == 1:
            lines.append(f"    func f{i}(_ x: Int) -> Int {{ let y = x &* {i}; return y &+ {index} }} // line {i}")
        elif index == 2:
            lines.append(f"export const f{i} = (x: number): number => x * {i} + {index}; // line {i}")
        elif index == 3:
            lines.append(f"def f{i}(x):\n    return x * {i} + {index}  # line {i}")
        else:
            lines.append(f"- item {i}: `code {i}` and **bold** text")
    if index in (0, 1):
        return ("struct Big {\n" + "\n".join(lines) + "\n}\n").encode()
    return ("\n".join(lines) + "\n").encode()


def file_path(n: int, files: int) -> str:
    ext, _ = EXTENSIONS[n % len(EXTENSIONS)]
    per_leaf = 50
    leaf = n // per_leaf
    top = leaf // 20
    mid = leaf % 20
    return f"modules/m{top:03d}/part{mid:02d}/file{n:05d}.{ext}"


def file_content(n: int, revision: int = 0) -> bytes:
    _, template = EXTENSIONS[n % len(EXTENSIONS)]
    text = template.format(n=n)
    if revision:
        text += f"// revision {revision}\n" if n % len(EXTENSIONS) in (0, 1, 3) else f"# revision {revision}\n"
    return text.encode()


def data(out, payload: bytes) -> None:
    out.write(b"data %d\n" % len(payload))
    out.write(payload)
    out.write(b"\n")


def generate(out, files: int, commits: int, width: int, rng: random.Random) -> list[str]:
    """Пишет поток fast-import; возвращает имена влитых веток (их ссылки удаляются после импорта)."""
    timestamp = 1_700_000_000
    mark = 0
    revisions: dict[int, int] = {}

    def committer() -> bytes:
        nonlocal timestamp
        timestamp += 60
        author = rng.choice(["Ann Example <ann@example.invalid>", "Bob Example <bob@example.invalid>",
                             "Cid Example <cid@example.invalid>"])
        return f"committer {author} {timestamp} +0000\n".encode()

    # Начальный коммит: всё дерево.
    mark += 1
    out.write(b"commit refs/heads/main\n")
    out.write(b"mark :%d\n" % mark)
    out.write(committer())
    data(out, b"Initial import\n")
    for n in range(files):
        out.write(f"M 100644 inline {file_path(n, files)}\n".encode())
        data(out, file_content(n))
    for index, path in enumerate(BIG_FILES):
        out.write(f"M 100644 inline {path}\n".encode())
        data(out, big_content(index))
    out.write(b"\n")
    main_tip = mark

    # Ветки: имя → марка вершины. Коммит идёт в main, в активную ветку, новая ветка или merge.
    branches: dict[str, int] = {}
    branch_counter = 0
    merged: list[str] = []
    made = 1
    while made < commits:
        roll = rng.random()
        if branches and roll < 0.05:
            # Merge ветки в main.
            name = rng.choice(sorted(branches))
            tip = branches.pop(name)
            merged.append(name)
            mark += 1
            out.write(b"commit refs/heads/main\n")
            out.write(b"mark :%d\n" % mark)
            out.write(committer())
            data(out, f"Merge branch '{name}'\n".encode())
            out.write(b"from :%d\n" % main_tip)
            out.write(b"merge :%d\n\n" % tip)
            main_tip = mark
            made += 1
            continue
        if len(branches) < width - 1 and roll < 0.11:
            branch_counter += 1
            branches[f"feature/b{branch_counter:05d}"] = main_tip
            continue
        # Обычный коммит: правка 1–3 файлов в main или в одной из веток.
        if branches and rng.random() < 0.7:
            name = rng.choice(sorted(branches))
            parent = branches[name]
            ref = "refs/heads/" + name
        else:
            name, parent, ref = None, main_tip, "refs/heads/main"
        mark += 1
        out.write(f"commit {ref}\n".encode())
        out.write(b"mark :%d\n" % mark)
        out.write(committer())
        changed = [rng.randrange(files) for _ in range(rng.randint(1, 3))]
        data(out, f"Change {', '.join(str(n) for n in changed)}\n\nCommit number {made}.\n".encode())
        out.write(b"from :%d\n" % parent)
        for n in changed:
            revisions[n] = revisions.get(n, 0) + 1
            out.write(f"M 100644 inline {file_path(n, files)}\n".encode())
            data(out, file_content(n, revisions[n]))
        out.write(b"\n")
        if name is None:
            main_tip = mark
        else:
            branches[name] = mark
        made += 1

    # Незакрытые ветки остаются ссылками (их коммиты видны в логе --all).
    out.write(b"reset refs/heads/main\n")
    out.write(b"from :%d\n\n" % main_tip)
    out.write(b"done\n")
    return merged


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("path")
    parser.add_argument("--files", type=int, default=50_000)
    parser.add_argument("--commits", type=int, default=30_000)
    parser.add_argument("--width", type=int, default=12)
    parser.add_argument("--seed", type=int, default=20261210)
    args = parser.parse_args()

    if os.path.exists(args.path):
        print(f"{args.path} already exists", file=sys.stderr)
        return 2
    os.makedirs(args.path)
    git = ["git", "-C", args.path]
    subprocess.run(git + ["init", "-q", "-b", "main"], check=True)
    importer = subprocess.Popen(git + ["fast-import", "--quiet", "--done"], stdin=subprocess.PIPE)
    merged = generate(importer.stdin, args.files, args.commits, args.width, random.Random(args.seed))
    importer.stdin.close()
    if importer.wait() != 0:
        return 1
    # Влитые ветки удаляются, как в живом репозитории: остаются main и открытые ветки.
    deletes = "".join(f"delete refs/heads/{name}\n" for name in merged)
    subprocess.run(git + ["update-ref", "--stdin"], input=deletes, text=True, check=True)
    subprocess.run(git + ["checkout", "-q", "-f", "main"], check=True)
    # Незакоммиченная правка: дифф рабочего дерева и отметки изменений в редакторе.
    with open(os.path.join(args.path, BIG_FILES[0]), "ab") as handle:
        handle.write(b"// uncommitted change for the budget smoke\n")
    head = subprocess.run(git + ["rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
    print(json.dumps({"path": os.path.abspath(args.path), "head": head, "open_files": BIG_FILES,
                      "diff_file": BIG_FILES[0]}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
