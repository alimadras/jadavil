import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PARSER = HERE.parent
TOOLS = PARSER.parent
for p in (str(PARSER), str(TOOLS), str(TOOLS / "wiki_seed")):
    if p not in sys.path:
        sys.path.insert(0, p)
