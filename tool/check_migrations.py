#!/usr/bin/env python3
"""Проверка миграций базы — чтобы не копился долг.

Запускается в сборке (GitHub Actions) при каждом изменении и при каждом запросе на слияние.
Падает, если:
  1. два разных файла миграций получили один номер (например, два 053_*.sql);
  2. миграция не попала в supabase/all_in_one.sql (новый проект собирается только из него);
  3. у новой миграции (номер выше ROLLBACK_REQUIRED_AFTER) нет файла отката NNN_*_rollback.sql;
  4. файл отката есть, а самой миграции с таким именем нет.

Запуск вручную:  python3 tool/check_migrations.py
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "supabase"
# старые миграции до этого номера написаны без отката — их не трогаем, новые обязаны иметь откат
ROLLBACK_REQUIRED_AFTER = 52

NAME = re.compile(r"^(\d{3})([a-z]?)_(.+)\.sql$")
STATEMENT = re.compile(r"^\s*(create|alter|insert|update|delete|revoke|grant|drop|comment)\b", re.I)


def norm(line: str) -> str:
    return " ".join(line.split()).lower()


def main() -> int:
    errors: list[str] = []
    all_in_one = ROOT / "all_in_one.sql"
    big = {norm(l) for l in all_in_one.read_text(encoding="utf-8").splitlines()}

    migrations: dict[str, list[str]] = {}
    rollbacks: list[Path] = []
    for f in sorted(ROOT.glob("*.sql")):
        m = NAME.match(f.name)
        if not m:
            continue
        if f.stem.endswith("_rollback"):
            rollbacks.append(f)
            continue
        key = m.group(1) + m.group(2)
        migrations.setdefault(key, []).append(f.name)

        # 2. миграция есть в all_in_one.sql: все её команды-строки должны там встречаться
        lines = [l for l in f.read_text(encoding="utf-8").splitlines() if STATEMENT.match(l)]
        missing = [l.strip() for l in lines if norm(l) not in big]
        if lines and len(missing) == len(lines):
            errors.append(f"{f.name}: not in all_in_one.sql — add it to the end of all_in_one.sql")
        elif missing:
            errors.append(f"{f.name}: {len(missing)} line(s) differ from all_in_one.sql, e.g. «{missing[0][:90]}»")

        # 3. у новых миграций обязателен откат
        if int(m.group(1)) > ROLLBACK_REQUIRED_AFTER and not (ROOT / f"{f.stem}_rollback.sql").exists():
            errors.append(f"{f.name}: no rollback file — add {f.stem}_rollback.sql")

    # 1. один номер — одна миграция
    for key, names in migrations.items():
        if len(names) > 1:
            errors.append(f"number {key} is used twice: {', '.join(names)} — give the newer one the next free number")

    # 4. откат без миграции
    for r in rollbacks:
        base = r.name.replace("_rollback.sql", ".sql")
        if not (ROOT / base).exists():
            errors.append(f"{r.name}: there is no {base}")

    last = max(int(k[:3]) for k in migrations) if migrations else 0
    if errors:
        for e in errors:
            print(f"::error::migrations: {e}")
        print(f"{len(errors)} problem(s). Next free number: {last + 1:03d}")
        return 1
    print(f"migrations OK: {len(migrations)} files, last {last:03d}, next free number {last + 1:03d}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
