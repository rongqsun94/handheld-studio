"""Measure and record allocated storage for CI work products."""

import json
from pathlib import Path
import subprocess
import tempfile


LIMIT_KIB = 39_062_500


def measure(paths):
    # Parent directories already include their children, such as builds in the project.
    resolved = {name: path.resolve() for name, path in paths.items()}
    measured = {}
    components = {}
    for name, path in sorted(resolved.items(), key=lambda item: len(item[1].parts)):
        parent = next((key for key, directory in measured.items()
                       if path == directory or directory in path.parents), None)
        entry = {'path': str(path)}
        if parent is not None:
            entry['includedIn'] = parent
        elif path.exists():
            receipt = subprocess.check_output(['du', '-sk', str(path)], text=True)
            entry['kib'] = int(receipt.split(maxsplit=1)[0])
            measured[name] = path
        else:
            entry['kib'] = 0
        components[name] = entry
    return components


def save(report_path, report):
    with tempfile.NamedTemporaryFile(mode='w', dir=report_path.parent, delete=False) as stream:
        pending = Path(stream.name)
    try:
        pending.write_text(json.dumps(report, indent=2, sort_keys=True) + '\n', encoding='utf-8')
        pending.replace(report_path)
    finally:
        pending.unlink(missing_ok=True)
