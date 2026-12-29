"""Read spreadsheets and documents with the standard library only.

  .xlsx  zip + SpreadsheetML (shared strings, inline strings, numbers,
         date-formatted cells as Excel serials, 1900 and 1904 systems)
  .csv   csv module (UTF-8, BOM tolerated; ; or , or tab sniffed)
  .docx  zip + WordprocessingML (paragraphs, table cells as paragraphs)
  .txt / .md  paragraphs split on blank lines
  .pdf   `pdftotext` (poppler) when on PATH, else pypdf if installed
  .xls   only with xlrd installed; otherwise save the sheet as .xlsx/.csv

Prose readers return Units (text + where it came from); table readers
return Tables (headers + rows of cell values).
"""
from __future__ import annotations

import csv
import datetime as dt
import io
import re
import shutil
import subprocess
import zipfile
from dataclasses import dataclass
from pathlib import Path
from xml.etree import ElementTree as ET

NS_MAIN = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
NS_REL = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
NS_PKG = "{http://schemas.openxmlformats.org/package/2006/relationships}"
NS_W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"

TABLE_EXT = {".xlsx", ".csv", ".tsv", ".xls"}
PROSE_EXT = {".docx", ".txt", ".md", ".pdf"}


class ReadError(Exception):
    pass


@dataclass
class Unit:
    text: str
    where: str  # "p. 3", "paragraph 12"


@dataclass
class Table:
    sheet: str
    headers: list[str]
    rows: list[list]  # cell values: str, int, float, datetime.date or None
    first_row: int  # spreadsheet row number of rows[0]


# ---- spreadsheets ----------------------------------------------------------

def _col_index(ref: str) -> int:
    letters = re.match(r"[A-Z]+", ref).group(0)
    n = 0
    for ch in letters:
        n = n * 26 + ord(ch) - 64
    return n - 1


_DATE_FMT_IDS = set(range(14, 23)) | set(range(45, 48))


def _date_styles(z: zipfile.ZipFile) -> set[int]:
    """Indexes of cell styles (cellXfs) that format a number as a date."""
    try:
        root = ET.fromstring(z.read("xl/styles.xml"))
    except KeyError:
        return set()
    custom = {}
    for nf in root.iter(f"{NS_MAIN}numFmt"):
        code = nf.get("formatCode", "").lower()
        code = re.sub(r'"[^"]*"|\[[^\]]*\]', "", code)
        custom[int(nf.get("numFmtId"))] = bool(re.search(r"[dy]", code)) and "h" not in code[:2]
    out = set()
    xfs = root.find(f"{NS_MAIN}cellXfs")
    if xfs is None:
        return out
    for i, xf in enumerate(xfs.findall(f"{NS_MAIN}xf")):
        fid = int(xf.get("numFmtId", "0"))
        if fid in _DATE_FMT_IDS or custom.get(fid):
            out.add(i)
    return out


def excel_serial_to_date(v: float, date1904: bool = False) -> dt.date:
    base = dt.date(1904, 1, 1) if date1904 else dt.date(1899, 12, 30)  # 1900 leap-year bug folded in
    return base + dt.timedelta(days=int(v))


def read_xlsx(path: Path) -> list[Table]:
    try:
        z = zipfile.ZipFile(path)
    except zipfile.BadZipFile as e:
        raise ReadError(f"{path.name}: not an .xlsx file ({e})")
    with z:
        shared: list[str] = []
        if "xl/sharedStrings.xml" in z.namelist():
            for si in ET.fromstring(z.read("xl/sharedStrings.xml")).findall(f"{NS_MAIN}si"):
                shared.append("".join(t.text or "" for t in si.iter(f"{NS_MAIN}t")))
        wb = ET.fromstring(z.read("xl/workbook.xml"))
        pr = wb.find(f"{NS_MAIN}workbookPr")
        date1904 = pr is not None and pr.get("date1904") in ("1", "true")
        rels = {r.get("Id"): r.get("Target") for r in ET.fromstring(z.read("xl/_rels/workbook.xml.rels"))
                .findall(f"{NS_PKG}Relationship")}
        styles = _date_styles(z)
        tables = []
        for sh in wb.iter(f"{NS_MAIN}sheet"):
            target = rels.get(sh.get(f"{NS_REL}id"), "")
            target = target.lstrip("/")
            name = target if target.startswith("xl/") else "xl/" + target
            grid: dict[int, dict[int, object]] = {}
            for row in ET.fromstring(z.read(name)).iter(f"{NS_MAIN}row"):
                r = int(row.get("r"))
                for c in row.findall(f"{NS_MAIN}c"):
                    ref, t = c.get("r"), c.get("t")
                    v = c.find(f"{NS_MAIN}v")
                    if t == "inlineStr":
                        val = "".join(x.text or "" for x in c.iter(f"{NS_MAIN}t"))
                    elif v is None or v.text is None:
                        continue
                    elif t == "s":
                        val = shared[int(v.text)]
                    elif t in ("str", "e"):
                        val = v.text
                    elif t == "b":
                        val = v.text == "1"
                    else:
                        num = float(v.text)
                        if int(c.get("s", "0")) in styles:
                            val = excel_serial_to_date(num, date1904)
                        else:
                            val = int(num) if num.is_integer() else num
                    grid.setdefault(r, {})[_col_index(ref)] = val
            tables.append(_grid_to_table(sh.get("name") or "Sheet", grid))
        return [t for t in tables if t.headers]


def _grid_to_table(sheet: str, grid: dict[int, dict[int, object]]) -> Table:
    if not grid:
        return Table(sheet, [], [], 0)
    rows = sorted(grid)
    # Header: the first row with at least two text cells.
    head = next((r for r in rows if sum(1 for v in grid[r].values() if isinstance(v, str) and v.strip()) >= 2), rows[0])
    width = max(max(c.keys()) for c in grid.values()) + 1
    headers = [str(grid[head].get(i, "") or "").strip() for i in range(width)]
    data = [[grid[r].get(i) for i in range(width)] for r in rows if r > head]
    return Table(sheet, headers, data, head + 1)


def read_csv(path: Path) -> list[Table]:
    raw = path.read_bytes().decode("utf-8-sig", errors="replace")
    try:
        dialect = csv.Sniffer().sniff(raw[:4096], delimiters=",;\t")
    except csv.Error:
        dialect = csv.excel_tab if path.suffix == ".tsv" else csv.excel
    rows = [r for r in csv.reader(io.StringIO(raw), dialect) if any(c.strip() for c in r)]
    if not rows:
        return []
    width = max(len(r) for r in rows)
    pad = [r + [""] * (width - len(r)) for r in rows]
    return [Table(path.stem, [h.strip() for h in pad[0]], [[c if c.strip() else None for c in r] for r in pad[1:]], 2)]


def read_xls(path: Path) -> list[Table]:
    try:
        import xlrd  # type: ignore
    except ImportError:
        raise ReadError(f"{path.name}: old .xls needs the xlrd package; or save it as .xlsx or .csv")
    book = xlrd.open_workbook(str(path))
    tables = []
    for sh in book.sheets():
        grid = {}
        for r in range(sh.nrows):
            for c in range(sh.ncols):
                cell = sh.cell(r, c)
                if cell.ctype in (0, 6):
                    continue
                val = cell.value
                if cell.ctype == 3:
                    val = dt.date(*xlrd.xldate_as_tuple(val, book.datemode)[:3])
                elif isinstance(val, float) and val.is_integer():
                    val = int(val)
                grid.setdefault(r + 1, {})[c] = val
        tables.append(_grid_to_table(sh.name, grid))
    return [t for t in tables if t.headers]


# ---- documents -------------------------------------------------------------

def read_docx(path: Path) -> list[Unit]:
    try:
        z = zipfile.ZipFile(path)
    except zipfile.BadZipFile as e:
        raise ReadError(f"{path.name}: not a .docx file ({e})")
    with z:
        root = ET.fromstring(z.read("word/document.xml"))
    units = []
    for i, p in enumerate(root.iter(f"{NS_W}p"), 1):
        parts = []
        for node in p.iter():
            if node.tag == f"{NS_W}t":
                parts.append(node.text or "")
            elif node.tag in (f"{NS_W}tab",):
                parts.append(" ")
            elif node.tag in (f"{NS_W}br", f"{NS_W}cr"):
                parts.append("\n")
        text = re.sub(r"[ \t]+", " ", "".join(parts)).strip()
        if text:
            units.append(Unit(text, f"paragraph {i}"))
    return units


def _paragraphs(text: str, where_prefix: str) -> list[Unit]:
    out = []
    for i, para in enumerate(re.split(r"\n\s*\n", text), 1):
        t = re.sub(r"(?<!\n)\n(?!\n)", " ", para)  # rewrap hard-wrapped lines
        t = re.sub(r"-\s+(?=[a-z])", "", t) if re.search(r"\w-\s+[a-z]", t) else t  # de-hyphenate
        t = re.sub(r"\s+", " ", t).strip()
        if t:
            out.append(Unit(t, f"{where_prefix}paragraph {i}" if where_prefix else f"paragraph {i}"))
    return out


def read_text(path: Path) -> list[Unit]:
    return _paragraphs(path.read_bytes().decode("utf-8-sig", errors="replace"), "")


def read_pdf(path: Path) -> list[Unit]:
    pages: list[str] | None = None
    if shutil.which("pdftotext"):
        p = subprocess.run(["pdftotext", "-enc", "UTF-8", str(path), "-"], capture_output=True)
        if p.returncode == 0:
            pages = p.stdout.decode("utf-8", errors="replace").split("\f")
    if pages is None:
        try:
            from pypdf import PdfReader  # type: ignore
        except ImportError:
            raise ReadError(f"{path.name}: PDFs need pdftotext (poppler-utils) or the pypdf package")
        pages = [pg.extract_text() or "" for pg in PdfReader(str(path)).pages]
    units = []
    for n, page in enumerate(pages, 1):
        for u in _paragraphs(page, f"p. {n}, "):
            units.append(u)
    if not units:
        raise ReadError(f"{path.name}: no text found (a scanned PDF needs OCR first)")
    return units


def read_any(path: Path) -> tuple[str, list]:
    """('table', [Table]) or ('prose', [Unit])."""
    if not path.is_file():
        raise ReadError(f"{path}: no such file")
    ext = path.suffix.lower()
    if ext == ".xlsx":
        return "table", read_xlsx(path)
    if ext in (".csv", ".tsv"):
        return "table", read_csv(path)
    if ext == ".xls":
        return "table", read_xls(path)
    if ext == ".docx":
        return "prose", read_docx(path)
    if ext in (".txt", ".md"):
        return "prose", read_text(path)
    if ext == ".pdf":
        return "prose", read_pdf(path)
    raise ReadError(f"{path.name}: unsupported file type {ext or '(none)'}")
