"""Parse a Wikipedia date page ("December_26") wikitext into bullet lines.

Used as a completeness check against the on-this-day feed, and as the only
place the item's own inline citations (<ref>{{cite book ...}}</ref>) can be
read, so each card gets a real source, not only the Wikipedia link.
"""
from __future__ import annotations

import html
import re
from dataclasses import dataclass, field

SECTIONS = {
    "events": "events",
    "births": "births",
    "deaths": "deaths",
    "holidays and observances": "holidays",
}

_H2 = re.compile(r"^==\s*([^=].*?)\s*==\s*$")
# "*[[795]] &ndash; text", "* 1862 &ndash; text", "*[[44 BC]] – text",
# "*[[AD 69|69]] – text"
_YEAR_LINE = re.compile(
    r"""^\*\s*
        (?:\[\[(?:[^\]|]*\|)?)?\s*        # optional [[target|
        (?:AD\s*)?(?P<year>\d{1,4})\s*
        (?P<bc>BC|BCE)?\s*
        (?:\]\])?\s*
        (?:&ndash;|–|—|-|&mdash;)\s*
        (?P<rest>.*)$""",
    re.X,
)
_REF_FULL = re.compile(r"<ref(?P<attrs>[^>/]*)>(?P<body>.*?)</ref>", re.S | re.I)
_REF_SELF = re.compile(r"<ref(?P<attrs>[^>]*)/>", re.I)
_REF_NAME = re.compile(r"""name\s*=\s*["']?([^"'>/]+?)["']?\s*(?:$|/|\s)""", re.I)


@dataclass
class Citation:
    kind: str                     # book | web | news | journal | text
    title: str | None = None
    chapter: str | None = None
    author: str | None = None
    publisher: str | None = None
    date: str | None = None
    page: str | None = None
    url: str | None = None
    isbn: str | None = None
    work: str | None = None

    def as_source(self) -> dict:
        d = {"kind": f"citation:{self.kind}"}
        for k in ("title", "chapter", "author", "publisher", "date", "page",
                  "url", "isbn", "work"):
            v = getattr(self, k)
            if v:
                d[k] = v
        return d


@dataclass
class WikiLine:
    section: str                  # events | births | deaths | holidays
    year: int | None              # historical numbering (-44 = 44 BC)
    text: str                     # plain text, no refs/markup
    links: list[str] = field(default_factory=list)
    citations: list[Citation] = field(default_factory=list)
    raw: str = ""


def parse_date_page(wikitext: str) -> list[WikiLine]:
    lines: list[WikiLine] = []
    named_refs: dict[str, str] = {}
    section: str | None = None
    last_year: int | None = None
    holiday_parent: WikiLine | None = None

    for raw in wikitext.splitlines():
        h = _H2.match(raw)
        if h:
            section = SECTIONS.get(h.group(1).strip().lower())
            last_year = None
            holiday_parent = None
            continue
        if section is None or not raw.startswith("*"):
            continue
        if section == "holidays":
            if raw.startswith("**"):
                # Sub-observance. The feed sends each one as its own item
                # whose text is "<parent>\n<child>", so mirror that: one line
                # per child, carrying the child's own links and refs. The
                # parent stays a line of its own.
                if holiday_parent is None:
                    continue
                body = raw.lstrip("*")
                refs = _extract_refs(body, named_refs)
                lines.append(WikiLine(
                    section=section, year=None,
                    text=holiday_parent.text + "\n" + _plain(body), links=_links(body),
                    citations=[c for c in (parse_citation(r) for r in refs) if c],
                    raw=raw,
                ))
                continue
            body = raw[1:]
            year = None
        else:
            m = _YEAR_LINE.match(raw)
            if m:
                year = int(m.group("year"))
                if m.group("bc"):
                    year = -year
                body = m.group("rest")
                last_year = year
            elif raw.startswith("**") and last_year is not None:
                # Nested item under a shared year bullet.
                year, body = last_year, raw.lstrip("*")
            else:
                continue
        refs = _extract_refs(body, named_refs)
        lines.append(WikiLine(
            section=section, year=year, text=_plain(body), links=_links(body),
            citations=[c for c in (parse_citation(r) for r in refs) if c],
            raw=raw,
        ))
        holiday_parent = lines[-1] if section == "holidays" else None
    return lines


def _extract_refs(body: str, named: dict[str, str]) -> list[str]:
    out: list[str] = []
    for m in _REF_FULL.finditer(body):
        content = m.group("body").strip()
        name = _REF_NAME.search(m.group("attrs") or "")
        if name:
            named[name.group(1).strip()] = content
        out.append(content)
    for m in _REF_SELF.finditer(body):
        name = _REF_NAME.search(m.group("attrs") or "")
        if name and name.group(1).strip() in named:
            out.append(named[name.group(1).strip()])
    return out


def _split_params(s: str) -> list[str]:
    """Split template params on top-level '|' (ignores | inside [[ ]] / {{ }})."""
    parts, depth_sq, depth_br, cur = [], 0, 0, []
    i = 0
    while i < len(s):
        two = s[i:i + 2]
        if two == "[[":
            depth_sq += 1; cur.append(two); i += 2; continue
        if two == "]]" and depth_sq:
            depth_sq -= 1; cur.append(two); i += 2; continue
        if two == "{{":
            depth_br += 1; cur.append(two); i += 2; continue
        if two == "}}" and depth_br:
            depth_br -= 1; cur.append(two); i += 2; continue
        ch = s[i]
        if ch == "|" and not depth_sq and not depth_br:
            parts.append("".join(cur)); cur = []
        else:
            cur.append(ch)
        i += 1
    parts.append("".join(cur))
    return parts


_CITE = re.compile(r"\{\{\s*cite\s+(\w+)\s*\|(.*)\}\}", re.S | re.I)


def parse_citation(ref: str) -> Citation | None:
    m = _CITE.search(ref)
    if not m:
        text = _plain(ref)
        return Citation(kind="text", title=text) if text else None
    kind = m.group(1).lower()
    params: dict[str, str] = {}
    for p in _split_params(m.group(2)):
        if "=" in p:
            k, v = p.split("=", 1)
            v = _plain(v)
            if v:
                params[k.strip().lower()] = v

    def first(*keys: str) -> str | None:
        for k in keys:
            if params.get(k):
                return params[k]
        return None

    author = first("author", "author1")
    if not author:
        last, given = first("last", "last1"), first("first", "first1")
        if last:
            author = f"{last}, {given}" if given else last
    if author and (params.get("last2") or params.get("author2")):
        author += " et al."
    return Citation(
        kind=kind if kind in ("book", "web", "news", "journal") else kind,
        title=first("title", "script-title", "trans-title"),
        chapter=first("chapter", "contribution", "entry"),
        author=author,
        publisher=first("publisher"),
        date=first("date", "year"),
        page=first("page", "pages", "at"),
        url=first("url", "chapter-url"),
        isbn=first("isbn"),
        work=first("work", "website", "newspaper", "journal", "magazine"),
    )


_LINK = re.compile(r"\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]*))?\]\]")
_EXT_LINK = re.compile(r"\[(?:https?:)?//[^\s\]]+\s+([^\]]+)\]")
_TEMPLATE = re.compile(r"\{\{[^{}]*\}\}")
_TAG = re.compile(r"<[^>]+>")


def _links(body: str) -> list[str]:
    body = _REF_FULL.sub("", body)
    return [normalize_title(m.group(1)) for m in _LINK.finditer(body)]


def _plain(s: str) -> str:
    s = _REF_FULL.sub("", s)
    s = _REF_SELF.sub("", s)
    for _ in range(4):  # nested templates, innermost first
        s2 = _TEMPLATE.sub(_template_text, s)
        if s2 == s:
            break
        s = s2
    s = _LINK.sub(lambda m: m.group(2) if m.group(2) is not None else m.group(1), s)
    s = _EXT_LINK.sub(lambda m: m.group(1), s)
    s = s.replace("'''", "").replace("''", "")
    s = _TAG.sub("", s)
    s = html.unescape(s)
    return re.sub(r"\s+", " ", s).strip()


def _template_text(m: re.Match) -> str:
    """Keep the visible text of a few inline templates; drop the rest."""
    inner = m.group(0)[2:-2]
    parts = _split_params(inner)
    name = parts[0].strip().lower()
    if name in ("lang", "transl", "nihongo", "nowrap", "small", "ill") and len(parts) > 1:
        return parts[-1] if name == "lang" else parts[1]
    if name in ("circa", "c."):
        return "c. " + (parts[1] if len(parts) > 1 else "")
    if name == "isbn" and len(parts) > 1:
        return "ISBN " + parts[1]
    return ""


def normalize_title(t: str) -> str:
    """'Battle_of_Trenton' / 'battle of Trenton' -> 'battle of trenton'."""
    t = html.unescape(t).replace("_", " ").strip()
    return re.sub(r"\s+", " ", t).lower()
