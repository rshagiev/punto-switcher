"""Generate Resources/endings.dat.txt from danakt/russian-words (MIT).
Download russian.txt at https://github.com/danakt/russian-words/tree/d68c007fe9260d2d40ce413f13f77335c5af1e62
and pass its path as the only argument. Keep russian-words-LICENSE.txt with the output.
"""
import hashlib
from pathlib import Path
import re
import sys

data = Path(sys.argv[1]).read_bytes()
if hashlib.sha256(data).hexdigest() != 'ba83a6c3b175e0a2258c775bd0d375aebdb005512bbb03bf85d43181a4786bf8':
    sys.exit('Unexpected russian.txt revision')
words = {w.replace('ё', 'е') for w in data.decode('cp1251').lower().splitlines()
         if re.fullmatch('[а-яё]{1,30}[бю]', w)}
Path('Resources/endings.dat.txt').write_text('\n'.join(sorted(words)) + '\n', encoding='utf8')
