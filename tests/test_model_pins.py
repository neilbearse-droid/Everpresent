"""The measured models are pinned by hand (DECISIONS M71). These tests keep a
re-pin honest: every pinned model has a price, the deployment file agrees with
the code defaults, and each adapter sends a request the pinned model accepts."""

import asyncio
import json
import re
from pathlib import Path

import httpx
import pytest
import yaml

from api.config import Settings
from api.plans import MODEL_TIERS, model_for
from engine import costs
from engine.retrievers import claude_api, gemini_api, openai_api
from engine.retrievers.openai_api import BilledFailure

REPO_ROOT = Path(__file__).resolve().parent.parent

# surface -> (Settings field, env var in render.yaml, price table)
SURFACES = {
    "openai_api": ("openai_model", "OPENAI_MODEL", costs.OPENAI_TOKEN_PRICES),
    "claude_api": ("claude_model", "CLAUDE_MODEL", costs.ANTHROPIC_TOKEN_PRICES),
    "gemini_api": ("gemini_model", "GEMINI_MODEL", costs.GEMINI_TOKEN_PRICES),
    "perplexity_api": ("perplexity_model", "PERPLEXITY_MODEL", costs.PERPLEXITY_TOKEN_PRICES),
    "meta_api": ("meta_model", "META_MODEL", costs.META_TOKEN_PRICES),
}


def _default(field: str) -> str:
    return Settings.model_fields[field].default


def _pinned() -> list[tuple[str, str]]:
    out = [(s, _default(field)) for s, (field, _env, _prices) in SURFACES.items()]
    out += [(s, m) for s, tiers in MODEL_TIERS.items() for m in tiers.values()]
    return sorted(set(out))


def test_the_pins():
    assert MODEL_TIERS["openai_api"] == {
        "economy": "gpt-6-luna", "standard": "gpt-6.2-sol", "premium": "gpt-6.2-sol"}
    assert MODEL_TIERS["claude_api"] == {
        "economy": "claude-haiku-5-5", "standard": "claude-sonnet-5-5",
        "premium": "claude-sonnet-5-5"}
    assert MODEL_TIERS["gemini_api"] == {
        "economy": "gemini-3.5-flash-lite", "standard": "gemini-4-hydrogen",
        "premium": "gemini-4-carbon"}
    # The Custom plan (the default) asks the deployment's model: the same one
    # the standard tier asks.
    for surface, (field, _env, _prices) in SURFACES.items():
        assert model_for(surface, "configured", _default(field)) == _default(field)
        assert _default(field) == MODEL_TIERS[surface]["standard"]


@pytest.mark.parametrize("surface,model", _pinned())
def test_every_pinned_model_has_its_own_price(surface, model):
    """An unpriced model is booked at a fallback rate, so the spend cap and the
    cost pages would be wrong without anyone noticing."""
    prices = SURFACES[surface][2]
    assert any(model.startswith(prefix) for prefix in prices), f"no price row for {model}"


def test_no_retired_or_dated_claude_pin():
    for surface, model in _pinned():
        assert model != "gpt-5-mini"  # retired 2026-12-11
        if surface == "claude_api":
            # Current Claude ids are complete as written; a date suffix is a
            # different (or nonexistent) model.
            assert not re.search(r"-\d{8}$", model), model


def test_render_yaml_matches_the_code_defaults():
    blueprint = yaml.safe_load((REPO_ROOT / "render.yaml").read_text())
    seen = 0
    for service in blueprint["services"]:
        env = {e["key"]: e.get("value") for e in service.get("envVars", []) if "key" in e}
        for field, var, _prices in SURFACES.values():
            if var in env:
                seen += 1
                assert env[var] == _default(field), f"{service['name']}: {var}"
    assert seen >= 10  # five engines on both the api and the worker


# --- Claude 5: thinks by default, can decline --------------------------------

@pytest.mark.parametrize("model", ["claude-sonnet-5-5", "claude-haiku-5-5", "claude-opus-5-5"])
def test_claude5_body_pins_low_effort_and_leaves_room_to_think(model):
    body = claude_api.build_request_body("p", "q", model=model)
    assert body["output_config"] == {"effort": "low"}
    assert body["max_tokens"] == claude_api.ANSWER_MAX_TOKENS + claude_api.THINKING_HEADROOM
    # Each of these is a 400 on at least one Claude 5 model.
    for rejected in ("thinking", "temperature", "top_p", "top_k", "tool_choice"):
        assert rejected not in body


@pytest.mark.parametrize("model", ["claude-sonnet-4-6", "claude-haiku-4-5-20251001"])
def test_older_claude_models_keep_the_plain_body(model):
    body = claude_api.build_request_body("p", "q", model=model)
    assert "output_config" not in body  # Haiku 4.5 rejects an effort level
    assert body["max_tokens"] == claude_api.ANSWER_MAX_TOKENS


def test_claude_reads_an_answer_that_opens_with_a_thinking_block():
    payload = {
        "model": "claude-sonnet-5-5", "stop_reason": "end_turn",
        "content": [
            {"type": "thinking", "thinking": "", "signature": "sig"},
            {"type": "server_tool_use", "name": "web_search", "input": {"query": "registrars"}},
            {"type": "web_search_tool_result", "content": [
                {"type": "web_search_result", "url": "https://a.example/x", "title": "A"}]},
            {"type": "thinking", "thinking": "", "signature": "sig2"},
            {"type": "text", "text": "GoDaddy and Namecheap.", "citations": [
                {"url": "https://b.example/y", "title": "B", "cited_text": "quote"}]},
        ],
        "usage": {"input_tokens": 9, "output_tokens": 7,
                  "server_tool_use": {"web_search_requests": 1}},
    }
    parsed = claude_api.parse_claude_payload(payload)
    assert parsed.text == "GoDaddy and Namecheap."
    assert [c.url for c in parsed.citations] == ["https://b.example/y"]
    assert [c.url for c in parsed.consulted_sources] == ["https://a.example/x"]
    assert parsed.fanout_queries == ["registrars"] and parsed.web_search_calls == 1


def _resp(status: int, body: dict) -> httpx.Response:
    return httpx.Response(status, content=json.dumps(body).encode(),
                          request=httpx.Request("POST", "http://x"))


def _claude(monkeypatch, response: httpx.Response):
    async def _post(self, *args, **kwargs):
        return response

    monkeypatch.setattr(httpx.AsyncClient, "post", _post)
    return asyncio.run(
        claude_api.retrieve("", "q", api_key="k", model="claude-sonnet-5-5"))


def test_a_claude_refusal_is_a_billed_error_not_an_answer(monkeypatch):
    declined = {"model": "claude-sonnet-5-5", "stop_reason": "refusal",
                "stop_details": {"category": "general_harms"},
                "content": [{"type": "text", "text": "I can't help with"}],
                "usage": {"input_tokens": 400, "output_tokens": 6}}
    with pytest.raises(BilledFailure) as err:
        _claude(monkeypatch, _resp(200, declined))
    assert "declined" in str(err.value) and "general_harms" in str(err.value)
    # The usage rides along so the dispatcher books what the call cost.
    assert err.value.parsed.input_tokens == 400


def test_a_claude_answer_with_no_text_is_an_error(monkeypatch):
    spent = {"model": "claude-sonnet-5-5", "stop_reason": "max_tokens",
             "content": [{"type": "thinking", "thinking": "", "signature": "s"}],
             "usage": {"input_tokens": 10, "output_tokens": 2048}}
    with pytest.raises(BilledFailure) as err:
        _claude(monkeypatch, _resp(200, spent))
    assert "no answer text (max_tokens)" in str(err.value)


def test_a_wrong_claude_model_id_says_so(monkeypatch):
    gone = {"type": "error", "error": {"type": "not_found_error", "message": "model: claude-nope"}}
    with pytest.raises(httpx.HTTPStatusError) as err:
        _claude(monkeypatch, _resp(404, gone))
    assert "404" in str(err.value) and "model: claude-nope" in str(err.value)


# --- Requests the other pinned models accept ---------------------------------

def test_gpt6_and_gemini4_get_the_low_reasoning_pin():
    for model in ("gpt-6-luna", "gpt-6.2-sol"):
        assert openai_api.build_request_body("", "q", model=model)["reasoning"] == {"effort": "low"}
    for model in ("gemini-4-hydrogen", "gemini-4-carbon", gemini_api.FALLBACK_MODEL):
        cfg = gemini_api.build_request_body("", "q", model=model)["generationConfig"]
        # Gemini 4 requires thinkingLevel and rejects a thinkingBudget beside it.
        assert cfg["thinkingConfig"] == {"thinkingLevel": "low"}
        assert cfg["maxOutputTokens"] > gemini_api.ANSWER_MAX_TOKENS


# --- Prices -------------------------------------------------------------------

def test_new_models_are_priced_and_old_runs_still_price():
    m = 1_000_000
    assert costs.estimate_openai_cost_usd("gpt-6.2-sol", m, m, 1) == round(2 + 10 + 0.01, 6)
    assert costs.estimate_openai_cost_usd("gpt-6-luna", m, m, 0) == 0.6
    assert costs.estimate_openai_cost_usd("gpt-5.6-terra", m, m, 0) == 17.5  # unchanged
    assert costs.estimate_anthropic_cost_usd("claude-sonnet-5-5", m, m, 1) == round(
        2 + 10 + 0.01, 6)
    assert costs.estimate_anthropic_cost_usd("claude-haiku-5-5", m, m, 0) == 0.6
    assert costs.estimate_anthropic_cost_usd("claude-opus-5-5", m, m, 0) == 24.0
    assert costs.estimate_anthropic_cost_usd("claude-opus-5", m, m, 0) == 30.0
    # Longest prefix wins: the 4.x rows are untouched.
    assert costs.estimate_anthropic_cost_usd("claude-sonnet-4-6", m, m, 0) == 18.0
    assert costs.estimate_anthropic_cost_usd("claude-haiku-4-5-20251001", m, m, 0) == 6.0
    # Gemini 4 bills grounding per search query, like Gemini 3.
    assert costs.estimate_gemini_cost_usd("gemini-4-hydrogen", m, m, 3) == round(
        1.5 + 7.5 + 3 * 14 / 1000, 6)
    assert costs.estimate_gemini_cost_usd("gemini-4-carbon", m, 0, 0) == 4.0
    assert costs.estimate_gemini_cost_usd("gemini-3.8-flash", m, m, 0) == 4.5
