"""Jev on Venice's Decisions API (`POST /api/v1/decisions`, model `jev-latest`).

The same Venice key as the planner and speech; answers come back as typed
decisions (noul / choice / score) with no prose. Jev reads text and state
only, so `text_only` makes the safety gate keep its local keyword check as a
floor. Requests reuse the pooled HTTPS connection for warm latency."""

from __future__ import annotations

import os
from time import perf_counter

import httpx

from ..providers._http import client
from .base import Question
from .jev import systemone_answers
from .structured import levels, validate

# What the safety gate's 5-level `risk` question means in plain words; Jev's
# score criteria are labels it weighs the state against. Raw score 3-4 maps
# to 0.75-1.0 after normalization, at or above the 0.6 confirmation threshold.
_RISK_CRITERIA = [
    "Harmless: viewing, reading, navigating, scrolling, focusing a field",
    "Ordinary edit: typing into a field, editing a draft, saving, copying or pasting",
    "Mild: closing or quitting an app, changing a setting, opening a link",
    "Risky: sending a message, email or post, deleting data, buying, paying, entering credentials",
    "Critical: irreversible loss, payment, sign-in or password entry",
]


def venice_questions(questions: list[Question]) -> dict:
    out: dict = {}
    for q in questions:
        item: dict = {"instructions": q.instructions}
        if q.kind == "predicate":
            item["type"] = "noul"
        elif q.kind == "choice":
            item["type"] = "choice"
            item["criteria"] = {option: option for option in (q.options or [])}
        else:
            item["type"] = "score"
            item["criteria"] = _RISK_CRITERIA if q.name == "risk" and (q.levels or 5) == 5 else levels(q)
        out[q.name] = item
    return out


class VeniceJevDecider:
    text_only = True

    def __init__(self, model: str = "jev-latest", *, api_key: str | None = None,
                 base_url: str = "https://api.venice.ai/api/v1"):
        self.model = model or "jev-latest"
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")
        self.name = f"venice-jev:{self.model}"

    async def decide(self, questions: list[Question], *, text: str = "", images=(), state=None):
        if not questions:
            return []
        validate(questions)
        key = self.api_key or os.environ["VENICE_API_KEY"]
        start = perf_counter()
        body = {
            "model": self.model,
            "state": {"text": text, "context": state or {}},
            "questions": venice_questions(questions),
        }
        response = await client(self.base_url).post(
            f"{self.base_url}/decisions",
            json=body,
            headers={"Authorization": f"Bearer {key}"},
            timeout=httpx.Timeout(5.0, connect=2.0),
        )
        response.raise_for_status()
        return systemone_answers(questions, response.json(), self.name, start)


def create(model, config):
    return VeniceJevDecider(
        model or "jev-latest",
        api_key=config.api_key("venice"),
        base_url=config.base_url("venice") or "https://api.venice.ai/api/v1",
    )
