"""Make tools/ and tools/wiki_seed importable under `python3 -I`."""
import sys
from pathlib import Path

WIKI_SEED = Path(__file__).resolve().parents[1]
TOOLS = WIKI_SEED.parent
REPO = TOOLS.parent
FIXTURES = Path(__file__).resolve().parent / "fixtures"

for p in (str(WIKI_SEED), str(TOOLS)):
    if p not in sys.path:
        sys.path.insert(0, p)
