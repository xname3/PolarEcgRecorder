#!/usr/bin/env python3
"""Check shipped English/Slovak catalogs and printf argument compatibility."""
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
argument = re.compile(r'%(?:\d+\$)?[-+0#]*\d*(?:\.\d+)?(?:ll|l|z)?[@diuoxXfFgGeEcs]')

def arguments(value):
    return [re.sub(r'^%\d+\$', '%', match) for match in argument.findall(value.replace('%%', ''))]

count = 0
for path in sorted((root / 'PolarEcgRecorder/Resources').glob('*.xcstrings')):
    catalog = json.loads(path.read_text())
    assert catalog['sourceLanguage'] == 'en', path
    for key, entry in catalog['strings'].items():
        values = {}
        for language in ('en', 'sk'):
            unit = entry['localizations'][language]['stringUnit']
            assert unit['state'] == 'translated', (path, key, language)
            assert unit['value'] or not key, (path, key, language)
            values[language] = unit['value']
        assert arguments(values['en']) == arguments(values['sk']), (key, values)
        count += 1
print(f'Validated {count} English/Slovak entries and their format arguments.')
