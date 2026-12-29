"""Bundle the standalone design studies into one portable HTML page."""
import json
from pathlib import Path

root = Path(__file__).resolve().parent
sources = {page.stem: page.read_text(encoding='utf-8') for page in sorted(root.glob('*.html'))}
template = (root / 'index.template').read_text(encoding='utf-8')
payload = json.dumps(sources, ensure_ascii=False).replace('<', '\\u003c')
out = root.parent / 'dist' / 'ink-studio.html'
out.parent.mkdir(exist_ok=True)
out.write_text(template.replace('INLINE_SOURCES', payload), encoding='utf-8')
