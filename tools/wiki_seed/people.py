"""Heuristic person detection from a page's short description.

Wikipedia short descriptions for people look like "American politician
(1732–1799)", "Founding Father, U.S. president from 1789 to 1797" or
"French footballer (born 2005)". Things that share the year-range shape
("Army of the United States (1775–1784)") are excluded by keyword.
wikidata.py replaces this with P31 = Q5 (human) when enrichment is on.
"""
from __future__ import annotations

import re

_YEARS = re.compile(
    r"\((?:c\.\s*|born\s+|died\s+|fl\.\s*)?\d{1,4}(?:\s*BC)?\s*(?:[–-]\s*(?:c\.\s*)?\d{1,4}(?:\s*BC)?)?\)"
    r"|\b(?:born|died)\s+(?:c\.\s*)?\d{1,4}", re.I)
_ROLE = re.compile(
    r"\b(politician|statesman|stateswoman|king|queen|emperor|empress|pope|president|"
    r"prime minister|footballer|cricketer|athlete|player|singer|actor|actress|writer|"
    r"author|poet|novelist|composer|conductor|general|admiral|caliph|sultan|imam|"
    r"dai|da'i|scholar|theologian|jurist|scientist|philosopher|painter|sculptor|"
    r"artist|musician|rapper|businessman|businesswoman|entrepreneur|saint|bishop|"
    r"archbishop|cardinal|priest|prince|princess|duke|duchess|count|countess|"
    r"monarch|ruler|leader|activist|journalist|engineer|mathematician|physicist|"
    r"chemist|astronomer|biologist|physician|explorer|pharaoh|khan|shah|tsar|czar|"
    r"aviator|astronaut|inventor|director|producer|lawyer|judge|soldier|officer|"
    r"diplomat|economist|historian|architect|founding father|guru|rabbi|"
    r"missionary|nun|monk|warrior|chieftain|regent|vizier|governor|mayor|"
    r"senator|minister|chancellor|monarch)\b", re.I)
_NOT_PERSON = re.compile(
    r"\b(army|navy|war|battle|conflict|siege|revolt|rebellion|revolution|party|"
    r"team|club|band|group|organi[sz]ation|company|corporation|ship|battleship|"
    r"aircraft|state|country|kingdom|empire|republic|city|town|village|dynasty|"
    r"film|album|song|novel|opera|series|treaty|act|law|event|disaster|earthquake|"
    r"election|church|cathedral|university|school|building|family|house of|"
    r"order|people|ethnic group|tribe|title|office|position|award|newspaper|"
    r"magazine|festival|holiday|observance|language|religion|genre|movement)\b", re.I)


def looks_like_person(description: str | None) -> bool:
    d = (description or "").strip()
    if not d:
        return False
    years, role = bool(_YEARS.search(d)), bool(_ROLE.search(d))
    if years and role:
        # "United States Army general (1820–1891)": a role plus a life span is a
        # person even when an organisation word appears.
        return True
    if _NOT_PERSON.search(d):
        return False
    return years or role
