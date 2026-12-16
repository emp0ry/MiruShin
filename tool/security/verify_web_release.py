import os
from pathlib import Path
import re
import sys


FORBIDDEN_CONTENT = {
    'private key': re.compile(rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----'),
    'GitHub credential': re.compile(rb'(?:gh[pousr]_[a-zA-Z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,})'),
    'deployment hook': re.compile(rb'/workers/builds/deploy_hooks/[A-Za-z0-9_-]{8,}'),
    'Turnstile test credential': re.compile(rb'[123]x0{16,}[A-Z]{2}(?![A-Za-z0-9_-])'),
    'MiruShin QA fixture': re.compile(rb'MIRUSHIN_QA_|qa-fixture|qa_account_main|preview-(one|two|three)@example\.test'),
    'private Supabase credential': re.compile(rb'sb_secret_[A-Za-z0-9_-]{16,}|\bsbp_[0-9a-fA-F]{40}\b'),
}


def inspect_release(root: Path, *, require_headers: bool = True) -> list[str]:
    issues = []
    required_files = ['index.html', 'main.dart.js']
    if require_headers:
        required_files.append('_headers')
    for required in required_files:
        if not (root / required).is_file():
            issues.append(f'Missing release artifact: {required}')
    headers = root / '_headers'
    if headers.is_file() and not headers.is_symlink():
        text = headers.read_text(encoding='utf-8')
        for protection in ("Content-Security-Policy: frame-ancestors 'none'", 'X-Frame-Options: DENY'):
            if f'  {protection}' not in text.splitlines():
                issues.append(f'Missing Web response protection: {protection}')

    for directory, folders, files in os.walk(root):
        for name in sorted(folders + files):
            item = Path(directory, name)
            relative = item.relative_to(root)
            if item.is_symlink():
                issues.append(f'Symbolic link in release artifact: {relative}')
            elif name.startswith(('.env', 'qa-')) or name.endswith(('.map', '.ddc.js')) or name == 'dart_sdk.js':
                issues.append(f'Development file in release artifact: {relative}')
            elif item.is_file():
                content = item.read_bytes()
                for category, pattern in FORBIDDEN_CONTENT.items():
                    if pattern.search(content):
                        issues.append(f'{category} in {relative}')
    return issues


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: verify_web_release.py <artifact directory>')
    problems = inspect_release(Path(sys.argv[1]))
    if problems:
        sys.exit('\n'.join(problems))
    print('Web release inputs passed environment checks.')
