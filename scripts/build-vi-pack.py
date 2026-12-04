#!/usr/bin/env python3
"""Merge en→vi maps and emit App/Resources/locale/vi.json."""
from __future__ import annotations
import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = Path(__file__).resolve().parent / 'vi-pack' / 'en-catalog.json'
MAP_DIR = Path(__file__).resolve().parent / 'vi-pack' / 'maps'
OUT = ROOT / 'App/Resources/locale/vi.json'
PH = re.compile(r'\{[^{}]+\}')

def load_maps() -> dict[str, str]:
    merged = {}
    for p in sorted(MAP_DIR.glob('*.json')):
        data = json.loads(p.read_text(encoding='utf-8'))
        if not isinstance(data, dict):
            raise SystemExit(f'{p} is not a dict')
        merged.update(data)
    return merged

def check_placeholders(en: str, vi: str) -> str | None:
    a, b = PH.findall(en), PH.findall(vi)
    if a != b:
        return f'placeholders {a} != {b}'
    # preserve ... vs … roughly ok
    return None

def main() -> int:
    catalog = json.loads(CATALOG.read_text(encoding='utf-8'))
    mapping = load_maps()
    missing = []
    problems = []
    def tr(en: str) -> str | None:
        if en in mapping:
            err = check_placeholders(en, mapping[en])
            if err:
                problems.append((en, mapping[en], err))
            return mapping[en]
        return None

    namespaces = {}
    missing_ns = {}
    total = 0
    translated = 0
    for ns, d in catalog['namespaces'].items():
        out = {}
        miss = {}
        for k, en in d.items():
            total += 1
            vi = tr(en)
            if vi is None:
                miss[k] = en
                missing.append((ns, k, en))
            else:
                out[k] = vi
                translated += 1
        namespaces[ns] = out
        if miss:
            missing_ns[ns] = len(miss)

    resolve = {}
    lt_total = lt_ok = 0
    for ns, d in catalog.get('localizedText', {}).items():
        for k, en in d.items():
            lt_total += 1
            vi = tr(en)
            if vi is None:
                missing.append((ns, k, en))
            else:
                resolve[en] = vi
                lt_ok += 1

    pack = {
        'namespaces': namespaces,
        'resolveText': resolve,
    }
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(pack, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

    print(f'registered {translated}/{total} keys')
    print(f'resolveText {lt_ok}/{lt_total}')
    print(f'map entries {len(mapping)}')
    print(f'placeholder problems {len(problems)}')
    print(f'missing {len(missing)}')
    if missing:
        Path('/tmp/dsh-i18n/missing.tsv').write_text(
            '\n'.join(f'{ns}\t{k}\t{en}' for ns,k,en in missing) + '\n', encoding='utf-8')
        print('wrote /tmp/dsh-i18n/missing.tsv')
    if problems:
        for en, vi, err in problems[:20]:
            print('PH', err, 'EN=', en, 'VI=', vi)
    return 0 if not missing and not problems else 1

if __name__ == '__main__':
    sys.exit(main())
