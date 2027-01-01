"""Consultant sweep, stream A: the mention detector (v3.1.0).

The sentences marked "consultant" are the ones the reviewer ran through the
old detector to show each defect; they are kept word for word."""

from pathlib import Path

from sqlmodel import select

from api.models import BrandProfile, Competitor, Tenant
from api.yaml_import import alias_warnings, import_config, parse_config_yaml
from engine.processing.mentions import DETECTOR_VERSION, detect_mentions, prose_only
from engine.processing.scoring import ResultSignals, score_entity

Comps = list[tuple[int | None, str, list[str]]]

# GoDaddy and SiteGround are mixed-case (matched in any case); Hostinger and
# Namecheap are single-capital (matched only where capitalised).
HOSTS: Comps = [(1, "Hostinger", []), (2, "Namecheap", []), (3, "SiteGround", [])]


def _detect(text: str, brand: str = "GoDaddy", comps: Comps | None = None):
    return detect_mentions(text, brand, [], HOSTS if comps is None else comps)


def _by_name(text: str, brand: str = "GoDaddy", comps: Comps | None = None):
    return {m.entity_name: m for m in _detect(text, brand, comps)}


def test_detector_version_is_bumped():
    assert DETECTOR_VERSION == "v3.1.0"


# --- a. a link is a citation, not a mention ---------------------------------


def test_chatgpt_inline_source_link_is_not_a_mention_for_either_kind_of_name():
    # consultant: the ChatGPT-style inline link.
    mixed = "Shared hosting starts cheap ([godaddy.com](https://www.godaddy.com/hosting))."
    single = "Shared hosting starts cheap ([hostinger.com](https://www.hostinger.com/hosting))."
    assert _detect(mixed) == []
    assert _detect(single) == []


def test_bare_urls_and_domain_tokens_are_not_mentions_for_either_kind_of_name():
    for text in (
        "Source: https://www.godaddy.com/pricing and https://www.hostinger.com/pricing.",
        "Compare plans at godaddy.com and hostinger.com before you buy.",
        "See www.godaddy.com/pricing or www.hostinger.com/pricing.",
        "Plans are listed on godaddy.com/hosting and hostinger.com/hosting.",
        "Write to support@godaddy.com or support@hostinger.com.",
        "[Plans](https://godaddy.com/a_(b)) and [plans](https://hostinger.com/x \"Hostinger\")",
    ):
        assert _detect(text) == [], text


def test_named_in_prose_and_linked_is_one_mention_at_the_prose_position():
    text = (
        "GoDaddy is a large registrar ([godaddy.com](https://www.godaddy.com/)), and "
        "Hostinger is cheaper ([hostinger.com](https://www.hostinger.com/))."
    )
    found = _detect(text)
    assert [(m.entity_name, m.rank) for m in found] == [("GoDaddy", 1), ("Hostinger", 2)]
    assert found[0].position == 0
    assert text[found[1].position:].startswith("Hostinger is cheaper")
    # The snippet is cut from the answer as written, link included.
    assert "https://www.godaddy.com/" in found[0].context_snippet


def test_a_link_whose_visible_text_is_the_name_counts_for_both_kinds():
    text = "Try [GoDaddy](https://www.godaddy.com/) or [Hostinger](https://www.hostinger.com/)."
    assert [m.entity_name for m in _detect(text)] == ["GoDaddy", "Hostinger"]


def test_a_domain_written_as_a_name_counts_for_both_kinds_but_not_with_a_path():
    text = "GoDaddy.com and Hostinger.com both sell domains."
    assert [m.entity_name for m in _detect(text)] == ["GoDaddy", "Hostinger"]
    assert _detect("Prices: GoDaddy.com/pricing, Hostinger.com/pricing") == []


def test_a_brand_whose_name_is_a_domain_is_still_found():
    # The name is the domain, so the lowercase token is the name here. (A
    # single-capital name such as "Booking.com" still has to be capitalised
    # in the text: that rule is unchanged.)
    found = detect_mentions("Many buyers start on cars.com.", "Cars", ["cars.com"], [])
    assert [m.matched_alias for m in found] == ["cars.com"]
    assert detect_mentions("Many buyers start on cars.com.", "Cars", [], []) == []
    found = _detect("Many travellers use Booking.com for hotels.", "Booking.com", [])
    assert [m.entity_name for m in found] == ["Booking.com"]


def test_prose_only_keeps_offsets_and_sentence_punctuation():
    text = "Good host (https://www.godaddy.com/x). Next: [a](https://b.org/c)!"
    cleaned = prose_only(text)
    assert len(cleaned) == len(text)
    assert "godaddy" not in cleaned and "b.org" not in cleaned
    assert cleaned.index("). Next") == text.index("). Next")
    assert cleaned.endswith("[a]" + " " * len("(https://b.org/c)") + "!")


def test_a_missing_space_after_a_full_stop_is_not_read_as_a_domain():
    found = _detect("Pricing is fair.Hostinger is the cheapest.It is popular.")
    assert [m.entity_name for m in found] == ["Hostinger"]


# --- b. sentiment: the brand's own clause, negation-aware --------------------


def test_sentiment_is_read_from_the_brands_own_clause():
    # consultant
    text = "GoDaddy's pricing is expensive but Namecheap is highly recommended and affordable"
    found = _by_name(text)
    assert found["GoDaddy"].sentiment == "negative"
    assert found["Namecheap"].sentiment == "positive"


def test_not_recommended_is_negative():
    # consultant: "not recommended" used to read positive.
    assert _by_name("GoDaddy is not recommended for beginners.")["GoDaddy"].sentiment == "negative"
    assert _by_name("Most reviewers say GoDaddy isn't recommended.")["GoDaddy"].rejected
    found = _by_name("For email, Hostinger is not the best option.")
    assert found["Hostinger"].sentiment == "negative" and not found["Hostinger"].rejected


def test_negators_flip_a_positive_word_and_emphasis_does_not():
    cases = {
        "Hostinger is no longer recommended by most reviewers.": "negative",
        "Hostinger is never the best value.": "negative",
        "Reviewers don't recommend the plans Hostinger sells.": "negative",
        "Hostinger is not only affordable but also trusted.": "positive",
        "I can't recommend Hostinger enough.": "positive",
        "Hostinger is not expensive.": "neutral",
        "No, Hostinger is the best.": "positive",
        "Hostinger has been highly criticized.": "negative",
    }
    for text, expected in cases.items():
        assert _by_name(text)["Hostinger"].sentiment == expected, text


def test_explicit_rejection_phrases():
    for text in (
        "Avoid GoDaddy if you can.",
        "I would avoid using GoDaddy.",
        "Stay away from GoDaddy.",
        "Steer clear of GoDaddy.",
        "I wouldn't recommend GoDaddy.",
        "We do not recommend GoDaddy for this.",
        "GoDaddy should be avoided.",
    ):
        mention = _by_name(text)["GoDaddy"]
        assert mention.rejected and mention.sentiment == "negative", text
    # A comma ends the reach of "avoid".
    assert not _by_name("To avoid downtime, GoDaddy offers backups.")["GoDaddy"].rejected


def test_a_name_made_of_sentiment_words_is_not_read_as_praise():
    comps: Comps = [(1, "Best Buy", [])]
    found = _by_name("You can get one at Best Buy.", "Acme", comps)
    assert found["Best Buy"].sentiment == "neutral"


def test_a_following_sentence_that_opens_with_a_pronoun_is_read():
    found = _by_name("Hostinger is a web host. It is highly recommended.")
    assert found["Hostinger"].sentiment == "positive"
    # Not when the next sentence is about someone else.
    found = _by_name("Hostinger is a web host. Namecheap is highly recommended.")
    assert found["Hostinger"].sentiment == "neutral"


# --- c. rank: a rejected brand does not lead ---------------------------------


def test_rejected_brand_does_not_take_rank_one():
    # consultant: GoDaddy used to come out rank 1, positive.
    text = "I would not recommend GoDaddy; avoid it. Namecheap is the best choice."
    found = _detect(text)
    assert [(m.entity_name, m.rank, m.sentiment, m.rejected) for m in found] == [
        ("Namecheap", 1, "positive", False),
        ("GoDaddy", 2, "negative", True),
    ]
    # Position is still where it was written.
    assert found[1].position == text.index("GoDaddy")


def test_rejected_mentions_rank_after_every_recommended_one_in_written_order():
    text = "Avoid GoDaddy. Skip SiteGround too. Hostinger is strong, and Namecheap is trusted."
    assert [(m.entity_name, m.rank) for m in _detect(text)] == [
        ("Hostinger", 1), ("Namecheap", 2), ("GoDaddy", 3), ("SiteGround", 4),
    ]


def test_a_rejected_brand_alone_is_named_but_not_first_pick():
    (only,) = _detect("Avoid GoDaddy.")
    assert only.rank == 2 and only.rejected
    # It was named, so it still counts toward the mention rate; it earns less
    # rank credit than a first pick would.
    rejected = score_entity([ResultSignals(mention_rank=only.rank, cited=False)])
    picked = score_entity([ResultSignals(mention_rank=1, cited=False)])
    assert rejected.mention_rate == picked.mention_rate == 1.0
    assert rejected.score < picked.score


# --- d. spaced CamelCase -----------------------------------------------------


def test_spaced_form_of_a_camelcase_name_is_the_same_entity():
    found = _detect("Go Daddy and Site Ground are the usual suggestions.")
    assert [(m.entity_name, m.matched_alias) for m in found] == [
        ("GoDaddy", "Go Daddy"), ("SiteGround", "Site Ground"),
    ]
    # One entity, one mention, whichever form comes first.
    assert len(_detect("Go Daddy (often written GoDaddy) is large.")) == 1


def test_spaced_form_needs_capitals_so_ordinary_words_do_not_match():
    assert _detect("The site ground to a halt, so go daddy-long-legs hunting.") == []


# --- f. import warnings ------------------------------------------------------

SMITH_LIKE = """
brand:
  name: Smith School of Business
  aliases: [Queen's Smith, Smith MBA, SSB]
competitors:
  - name: Rotman School of Management
    aliases: [Rotman, UofT Rotman]
  - name: Ivey Business School
    aliases: [Ivey]
"""


def test_the_short_alias_gap_the_warning_is_about_is_real():
    # consultant
    text = "Queen's University (Smith) and Rotman are top"
    spec = parse_config_yaml(SMITH_LIKE)
    comps: Comps = [(i, c.name, c.aliases) for i, c in enumerate(spec.competitors)]
    found = detect_mentions(text, spec.brand.name, spec.brand.aliases, comps)
    assert [m.entity_name for m in found] == ["Rotman School of Management"]
    # With the short form the warning suggests, both are found.
    found = detect_mentions(text, spec.brand.name, [*spec.brand.aliases, "Smith"], comps)
    assert [m.entity_type for m in found] == ["brand", "competitor"]


def test_import_warns_when_only_competitors_have_a_short_form():
    (warning,) = alias_warnings(parse_config_yaml(SMITH_LIKE))
    assert '"Smith School of Business"' in warning and '"Smith"' in warning
    assert "Rotman" in warning and "Ivey" in warning

    fixed = SMITH_LIKE.replace("[Queen's Smith, Smith MBA, SSB]", "[Smith, SSB]")
    assert alias_warnings(parse_config_yaml(fixed)) == []
    # No competitor has one either: nothing is uneven, so nothing to say.
    even = SMITH_LIKE.replace("[Rotman, UofT Rotman]", "[]").replace("[Ivey]", "[]")
    assert alias_warnings(parse_config_yaml(even)) == []


def test_bundled_smith_seed_gets_the_warning():
    seed = Path(__file__).resolve().parents[1] / "seeds" / "smith.yaml"
    warnings = alias_warnings(parse_config_yaml(seed.read_text(encoding="utf-8")))
    assert len(warnings) == 1 and "short form" in warnings[0]


def test_import_warns_about_a_one_word_ordinary_name_without_aliases():
    spec = parse_config_yaml(
        "brand: {name: Square}\n"
        "competitors:\n"
        "  - {name: Toast}\n"
        "  - {name: Stripe, aliases: [Stripe Payments]}\n"
        "  - {name: GoDaddy}\n"
    )
    warnings = alias_warnings(spec)
    assert len(warnings) == 2
    assert 'brand name "Square"' in warnings[0]
    assert 'competitor name "Toast"' in warnings[1]


def test_warnings_do_not_change_what_is_imported(db_session):
    tenant = Tenant(name="Smith", slug="smith-warn")
    db_session.add(tenant)
    db_session.commit()
    counts = import_config(db_session, tenant, parse_config_yaml(SMITH_LIKE))
    db_session.commit()
    assert counts["alias_warnings"] == 1 and counts["competitors"] == 2
    brand = db_session.exec(select(BrandProfile).where(BrandProfile.tenant_id == tenant.id)).one()
    assert brand.aliases == ["Queen's Smith", "Smith MBA", "SSB"]
    names = db_session.exec(select(Competitor.name).where(Competitor.tenant_id == tenant.id)).all()
    assert sorted(names) == ["Ivey Business School", "Rotman School of Management"]
