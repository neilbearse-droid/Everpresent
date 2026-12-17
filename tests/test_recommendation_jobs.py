"""One card per job, a varied top of the list, and one ranking everywhere
(DECISIONS M72)."""

import pytest
from sqlmodel import select

from api.answer_shape_service import objection_themes
from api.impact import assign_bands
from api.models import Intervention, Recommendation, RecommendationStatus
from api.recommendations_service import (
    Play,
    _merge_jobs,
    is_listed,
    ranked_open,
    set_status,
    start_here,
)


@pytest.fixture
def demo(db_session, monkeypatch, tmp_path):
    from api.config import get_settings
    from api.demo_client import build_demo_client
    from api.models import Tenant

    # Raw answers go to a temporary folder, never the deployment's /data.
    monkeypatch.setattr(get_settings(), "raw_storage_dir", str(tmp_path))
    build_demo_client(db_session)
    tenant = db_session.exec(select(Tenant).where(Tenant.slug == "demo-client")).one()
    return tenant


def _play(ref, branch, score, **kw):
    return Play(ref, branch, ref, f"{ref} text.", 10, "moderate", "", kw.pop("steps", [ref]),
                impact={"score": score, "measured": True}, **kw)


# --- one card per job ---------------------------------------------------------

def test_plays_about_one_page_fold_into_one_card_by_what_is_wrong():
    lost = _play("refresh:https://x.example/guide", "refresh", 9.0, page="/guide", kind="lost",
                 also="It also lost a citation.", also_steps=["Refresh it"])
    error = _play("at_risk:/guide", "broken_page", 2.0, page="/guide", kind="error",
                  steps=["Fix the error", "Re-check next run"])
    noindex = _play("own_page:noindex:/other", "own_page", 1.0, page="/other", kind="noindex")
    heads = _merge_jobs([lost, error, noindex])
    # The cause carries the card, whatever the scores say; the symptom folds in.
    assert heads["/guide"] is error and lost.merged_into == error.gap_ref
    assert not error.merged_into and not noindex.merged_into
    assert error.action_text.endswith("It also lost a citation.")
    assert error.steps == ["Fix the error", "Refresh it", "Re-check next run"]  # closing step last
    assert error.impact["score"] == 9.0  # ranked at the larger stake


def test_a_wrong_fact_and_the_page_that_states_it_are_one_card():
    acc = _play("accuracy:7", "accuracy", 5.0, fact_id=7, steps=["Old step", "Re-check over runs"],
                data={"engines": ["ChatGPT"], "others": ["https://rev.example/a"]})
    page = _play("own_page:facts:/plans", "own_page", 3.0, page="/plans", kind="facts", fact_id=7,
                 data={"path": "/plans", "said": "Starter is $19", "rule": "Starter is $12",
                       "fix": "Correct Starter on /plans"})
    other_fact = _play("own_page:facts:/about", "own_page", 1.0, page="/about", kind="facts",
                       fact_id=99, data={})
    _merge_jobs([acc, page, other_fact])
    assert page.merged_into == "accuracy:7" and not other_fact.merged_into
    assert acc.title == "Correct Starter on /plans" and acc.control == "own"
    assert "/plans says Starter is $19" in acc.action_text and "ChatGPT" in acc.action_text
    assert acc.steps[0].startswith("Correct the statement on /plans")
    assert "rev.example" in acc.steps[1] and acc.steps[-1] == "Re-check over runs"


def test_demo_list_has_one_card_per_job_and_hides_the_folded_plays(demo, db_session):
    ranked = ranked_open(db_session, demo.id)
    refs = [r.gap_ref for r in ranked]
    assert "own_page:facts:/help/plans" not in refs
    assert not any(r.startswith("refresh:") for r in refs)
    assert ranked[0].title == "Correct Starter plan on /help/plans"
    folded = db_session.exec(select(Recommendation).where(
        Recommendation.tenant_id == demo.id, Recommendation.merged_into != "")).all()
    assert len(folded) == 2 and not any(is_listed(r) for r in folded)
    # Every title on the list says what to do.
    verbs = ("Correct", "Build", "Upgrade", "Close", "Answer", "Get", "Make", "Cover", "Check",
             "Let", "Fix", "Stop", "Rework", "Redirect", "Win", "Give", "Publish", "Back",
             "Remove", "Submit")
    assert all(r.title.startswith(verbs) for r in ranked), [r.title for r in ranked]


def test_closing_a_card_closes_the_plays_folded_into_it(demo, db_session):
    from api import fixes_service

    head = db_session.exec(select(Recommendation).where(
        Recommendation.tenant_id == demo.id,
        Recommendation.gap_ref == "at_risk:/blog/website-cost-guide")).one()
    fixes_service.mark_done(db_session, head, description="Fixed the 500 and refreshed it")
    db_session.commit()
    member = db_session.exec(select(Recommendation).where(
        Recommendation.tenant_id == demo.id, Recommendation.merged_into == head.gap_ref)).one()
    assert member.status == RecommendationStatus.done
    # One job, one logged fix.
    fixes = db_session.exec(select(Intervention).where(
        Intervention.tenant_id == demo.id,
        Intervention.description == "Fixed the 500 and refreshed it")).all()
    assert len(fixes) == 1
    # A closed play is listed again (under Closed), never hidden for good.
    assert is_listed(member)


def test_dismissing_a_card_dismisses_what_it_carries(demo, db_session):
    head = ranked_open(db_session, demo.id)[0]
    set_status(db_session, head, RecommendationStatus.dismissed)
    db_session.commit()
    member = db_session.exec(select(Recommendation).where(
        Recommendation.tenant_id == demo.id,
        Recommendation.gap_ref == "own_page:facts:/help/plans")).one()
    assert member.status == RecommendationStatus.dismissed


# --- varied and ranked ----------------------------------------------------------

def _rec(i, category, band, branch="x"):
    return Recommendation(id=i, tenant_id=1, gap_ref=f"r{i:02d}", branch=branch, action_text="",
                          category=category, priority=100 - i, impact={"band": band, "score": 1})


def test_start_here_takes_the_biggest_job_in_each_area_before_a_second_in_any():
    ranked = [_rec(1, "content", "high"), _rec(2, "content", "high"), _rec(3, "content", "high"),
              _rec(4, "reviews", "medium"), _rec(5, "structure", "low"),
              _rec(6, "accuracy", "medium"), _rec(7, "content", "low")]
    picks = start_here(ranked, 4)
    # Rank order, three areas first; the low-impact structure job doesn't jump
    # the queue just for being a different area.
    assert [p.id for p in picks] == [1, 2, 4, 6]
    assert [p.id for p in start_here(ranked, 3)] == [1, 4, 6]
    # One area only: the list is simply its top.
    same = [_rec(i, "content", "high") for i in range(1, 6)]
    assert [p.id for p in start_here(same, 3)] == [1, 2, 3]
    assert start_here([], 3) == []


def test_demo_this_week_is_three_jobs_in_three_areas(demo, db_session):
    from api.briefing_service import briefing

    week = briefing(db_session, demo.id)["this_week"]
    assert len(week) == 3 and len({w["category"] for w in week}) == 3
    assert week[0]["rank"] == 1 and [w["rank"] for w in week] == sorted(w["rank"] for w in week)


def test_equal_scores_share_a_band():
    impacts = [{"score": 10.0, "measured": True}] + [
        {"score": 1.0, "measured": True} for _ in range(12)]
    assign_bands(impacts)
    assert impacts[0]["band"] == "high"
    assert len({i["band"] for i in impacts[1:]}) == 1  # a tie never straddles a boundary


# --- the caveat play ------------------------------------------------------------

@pytest.mark.parametrize("sentence,themes", [
    ("Acme is easy for beginners and has good templates, but support can be slow.", ["Support"]),
    ("Acme's editor is simple, though its e-commerce features are limited.", ["Features"]),
    ("Acme is expensive, but support is great.", ["Price"]),
    ("Although Acme is pricey, it has great support.", ["Price"]),
    ("Acme has strong templates and fast support.", []),
])
def test_an_objection_is_about_the_half_of_the_sentence_that_carries_it(sentence, themes):
    assert objection_themes(sentence) == themes


def test_demo_caveat_becomes_a_ranked_play_with_its_sentences(demo, db_session):
    ranked = ranked_open(db_session, demo.id)
    caveats = [r for r in ranked if r.branch == "objection"]
    assert caveats and all(r.category == "positioning" for r in caveats)
    top = caveats[0]
    assert top.gap_ref == "objection:Features" and "features" in top.title
    said = [t["label"] for t in top.targets if t["kind"] == "AI says"]
    assert said == ["Northpeak's editor is simple, though its e-commerce features are limited."]
    assert "answers that name you" in top.impact["basis"]
    # Praise isn't an objection: "easy for beginners, but support..." is about support.
    assert "objection:Ease of use" not in [r.gap_ref for r in ranked]
