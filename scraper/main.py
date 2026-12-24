import argparse
import sys
import time
import traceback
from datetime import datetime, timezone

from scraper.digest import DigestGenerator
from scraper.digest_personal import run_personal_digests
from scraper.fcm import FCMSender, TokenSendResult
from scraper.models import Article
from scraper.notified_cache import NotifiedCache
from scraper.sources.alert_rule_matcher import article_matches_rule
from scraper.sources.alert_rules import fetch_active_rules
from scraper.sources.cve_enrichment import enrich_articles
from scraper.sources.cve_severity import (
    CVE_TOPICS,
    severity_word_for_article,
    topic_for_article,
)
from scraper.sources.cve_tagger import enrich_with_cve_tags
from scraper.sources.github_releases import fetch_github_releases
from scraper.sources.ocp_lifecycles import fetch_ocp_lifecycles
from scraper.sources.ocp_versions import fetch_ocp_version_updates
from scraper.sources.operator_lifecycles import fetch_operator_lifecycles
from scraper.sources.rss import fetch_all_rss
from scraper.sources.user_rss import (
    fetch_articles_for_source,
    fetch_user_sources,
    update_source_error,
)
from scraper.sources.vex.announce import (
    articles_from_records,
    mark_announced,
    select_announcements,
)
from scraper.sources.vex.sync import sync_vex
from scraper.supabase_client import SupabaseClient


def _topic_label(topic: str) -> str:
    """'cve_high' -> 'High'. Display name for the batch push title."""
    return topic.removeprefix("cve_").capitalize()


def route_cve_articles(
    articles: list[Article],
) -> tuple[dict[str, list[Article]], list[Article]]:
    """Splits CVE articles into per-topic buckets plus an unroutable list.

    Pure — no I/O, no logging. The caller decides what to do with the
    unroutable ones (main() logs and skips them; the dry-run reports them).
    """
    routed: dict[str, list[Article]] = {topic: [] for topic in CVE_TOPICS}
    unroutable: list[Article] = []
    for article in articles:
        topic = topic_for_article(article)
        if topic is None:
            unroutable.append(article)
            continue
        routed[topic].append(article)
    return routed, unroutable


def curated_only(articles: list[Article]) -> list[Article]:
    """The articles a public topic may carry: none from a custom feed.

    A custom feed article is private to its owner (``submitted_by``). Its
    only push is through the owner's own alert rules.
    """
    return [a for a in articles if a.submitted_by is None]


def stored_unpushed_urls(client, urls: set[str]) -> set[str]:
    """Which of ``urls`` have a stored row that never got a CVE topic push:
    someone's custom feed article, or an article without the ``cve`` tag.

    Call it before the upserts, which overwrite both. Returns an empty set
    on any error.
    """
    if not urls:
        return set()
    try:
        rows = (
            client.client.table("articles")
            .select("url,submitted_by,tags")
            .in_("url", sorted(urls))
            .execute()
            .data
            or []
        )
    except Exception as e:
        print(f"Stored url lookup failed: {type(e).__name__}")
        return set()
    return {
        r["url"]
        for r in rows
        if r.get("submitted_by") is not None
        or "cve" not in (r.get("tags") or [])
    }


def push_cve_alerts(
    new_cves: list[Article],
    fcm: FCMSender,
    cache: NotifiedCache,
    dry_run: bool = False,
) -> tuple[dict[str, list[Article]], list[Article]]:
    """Routes each new CVE article to its severity topic and pushes.

    Per topic, mirrors the shape the single ``security`` topic used to have:
    one new CVE sends a detailed alert, several collapse into one batch. The
    busiest observed day (14 CVEs) becomes ~3 pushes rather than 14.

    Custom feed articles are never sent to a topic (``curated_only``), but
    they are marked notified like the rest, so they don't come back as new.

    Articles with no recognised severity are logged and skipped — never
    guessed into a bucket. They ARE still marked notified, so an article
    that will never be routable doesn't re-log on every hourly run.

    When ``dry_run`` is True this sends nothing and writes nothing (the
    ledger is left untouched), so it can be run against live data safely.
    """
    routed, unroutable = route_cve_articles(curated_only(new_cves))

    for article in unroutable:
        print(
            f"[cve_routing] no recognised severity on {article.url} "
            f"— skipping push"
        )

    sent_any = False
    for topic in CVE_TOPICS:
        group = routed[topic]
        if not group:
            continue

        # Space real sends out, but only BETWEEN them — never after the
        # last, which would just stall the rest of the run.
        if sent_any and not dry_run:
            time.sleep(1)
        sent_any = True

        if len(group) == 1:
            article = group[0]
            cve_id = next(
                (t for t in article.tags if t.startswith("CVE-")), "CVE"
            )
            # Title carries the article's own severity word, not the bucket
            # name — a Red Hat CVE says IMPORTANT, an NVD one says HIGH.
            severity = severity_word_for_article(article) or "unknown"
            if dry_run:
                print(
                    f"[dry-run] WOULD SEND -> {topic}: {cve_id} "
                    f"({severity}) — {article.title[:60]}"
                )
            else:
                fcm.send_cve_alert(
                    topic=topic,
                    cve_id=cve_id,
                    title=article.title,
                    severity=severity,
                    url=article.url,
                )
        else:
            label = _topic_label(topic)
            first = group[0]
            body = first.title[:80] + f" and {len(group) - 1} more..."
            if dry_run:
                ids = ", ".join(
                    next((t for t in a.tags if t.startswith("CVE-")), "CVE")
                    for a in group[:5]
                )
                more = "" if len(group) <= 5 else f", +{len(group) - 5} more"
                print(
                    f"[dry-run] WOULD SEND -> {topic}: batch of "
                    f"{len(group)} ({ids}{more})"
                )
            else:
                fcm.send_to_topic(
                    topic=topic,
                    title=f"🔴 {len(group)} New {label} CVEs",
                    body=body,
                    data={"type": "cve_batch", "count": len(group)},
                )

    if not dry_run:
        # Every new CVE article is marked, including the unroutable and
        # the private ones.
        cache.mark_notified([a.url for a in new_cves])

    return routed, unroutable


def merge_vex_articles(
    articles: list[Article], vex_articles: list[Article]
) -> tuple[list[Article], list[Article]]:
    """Adds the VEX announcements, de-duplicated by url, the VEX one winning.

    ``articles.url`` is the global unique key. An RSS or user feed entry can
    link the same Red Hat CVE page, and upserting both in one run would be
    last-writer-wins on the row. Returns ``(merged, displaced)``:
    ``displaced`` are the non-VEX articles dropped for sharing a VEX url.
    """
    vex_urls = {a.url for a in vex_articles}
    kept = [a for a in articles if a.url not in vex_urls]
    displaced = [a for a in articles if a.url in vex_urls]
    return kept + list(vex_articles), displaced


def announce_upserted(
    client,
    vex_articles: list[Article],
    upserted_urls: set[str],
    now: datetime,
    dry_run: bool,
) -> list[str]:
    """Stamps ``announced_at`` for the VEX CVEs whose article upsert landed.

    Never in a dry run. A VEX article that failed to upsert, or that
    enrichment dropped, stays unannounced and is retried next run. Returns
    the CVE ids handed to ``mark_announced`` ([] in a dry run).
    """
    if dry_run:
        return []
    ids = [
        next(t for t in a.tags if t.startswith("CVE-"))
        for a in vex_articles
        if a.url in upserted_urls
    ]
    if ids:
        mark_announced(client.client, ids, now)
    return ids


def _report_vex_announcements(
    vex_articles: list[Article], new_cve_urls: set[str]
) -> None:
    """One line per VEX announcement. ``notified`` marks one whose url the
    ledger already has as pushed (an earlier article had that url, e.g. from
    the retired Hydra list fetch): it would be
    upserted and announced, but not pushed again."""
    print(f"VEX announcements: {len(vex_articles)} (would announce; nothing")
    print("        written: no upsert, announced_at untouched)")
    print()
    if not vex_articles:
        print("  (none eligible)")
        print()
        return
    counts: dict[str, int] = {}
    already = 0
    for article in vex_articles:
        cve_id = next(
            (t for t in article.tags if t.startswith("CVE-")), "CVE"
        )
        word = severity_word_for_article(article) or "<none>"
        topic = topic_for_article(article) or "<unroutable>"
        counts[topic] = counts.get(topic, 0) + 1
        published = (
            article.published_at.isoformat() if article.published_at else "-"
        )
        pushed = "" if article.url in new_cve_urls else "  notified"
        if pushed:
            already += 1
        print(f"  {cve_id:<18} {word:<10} {topic:<14} {published}{pushed}")
    print()
    for topic in [*CVE_TOPICS, "<unroutable>"]:
        if topic in counts:
            print(f"  {topic:<14} {counts[topic]:>4}")
    print(f"  already notified (no push): {already}")
    print()


def _report_dry_run(
    all_articles: list[Article],
    new_cves: list[Article],
    fcm: FCMSender,
    cache: NotifiedCache,
    vex_articles: list[Article] | None = None,
) -> None:
    """Prints the routing distribution without sending or writing anything.

    Reports TWO views, because either alone is misleading:

    1. Every cve-tagged article this run saw, ledger ignored. In steady
       state the ledger has already marked them all notified, so view 2 is
       empty and proves nothing about the mapping. This view is what shows
       the Red Hat words (`important`/`moderate`) actually being caught.
    2. The real would-send set after the notified filter. This is what an
       actual run would do right now — and an empty result here IS the
       idempotency proof.

    Both views leave custom feed articles out, as a real run does. Only
    their number is printed.
    """
    cve_tagged = [a for a in all_articles if "cve" in a.tags]
    all_cves = curated_only(cve_tagged)
    private_count = len(cve_tagged) - len(all_cves)
    new_curated = curated_only(new_cves)
    routed, unroutable = route_cve_articles(all_cves)

    print()
    print("=" * 60)
    print("DRY RUN — no Firebase calls, no ledger writes")
    print("=" * 60)
    print()
    print(f"View 1: routing across ALL {len(all_cves)} cve-tagged articles")
    print(f"        ({private_count} from custom feeds left out: private)")
    print("        (notified ledger ignored — proves the mapping)")
    print()

    word_counts: dict[str, int] = {}
    for article in all_cves:
        word = severity_word_for_article(article)
        key = word or "<none>"
        word_counts[key] = word_counts.get(key, 0) + 1

    for topic in CVE_TOPICS:
        words = sorted(
            f"{w}={n}"
            for w, n in word_counts.items()
            if w != "<none>" and topic_for_word(w) == topic
        )
        detail = f"   [{', '.join(words)}]" if words else ""
        print(f"  {topic:<14} {len(routed[topic]):>4}{detail}")
    print(f"  {'<unroutable>':<14} {len(unroutable):>4}")
    print()

    if unroutable:
        print("  Unroutable articles (would be logged + skipped, not sent):")
        for article in unroutable[:10]:
            print(f"    - {article.url}")
        print()

    print(f"View 2: real would-send set — {len(new_curated)} un-notified CVE(s)")
    print()
    if not new_curated:
        print("  (nothing new — every cve-tagged article is already marked")
        print("   notified, so a real run would send zero pushes. This is")
        print("   the idempotency guarantee holding.)")
    else:
        push_cve_alerts(new_curated, fcm, cache, dry_run=True)
    print()
    _report_vex_announcements(
        vex_articles or [], {a.url for a in new_curated}
    )
    print("=" * 60)


def topic_for_word(word: str) -> str | None:
    """Topic for a raw severity word — thin wrapper for the dry-run report."""
    from scraper.sources.cve_severity import SEVERITY_TOPICS

    return SEVERITY_TOPICS.get(word)


def main(dry_run_push: bool = False) -> None:
    print(
        f"=== OpenShift News Scraper started === {datetime.now(timezone.utc).isoformat()}"
    )

    client = SupabaseClient()

    rss_articles = [enrich_with_cve_tags(a) for a in fetch_all_rss()]
    github_articles = [
        enrich_with_cve_tags(a) for a in fetch_github_releases()
    ]
    try:
        result = (
            client.client.table("ocp_versions").select("id").limit(1).execute()
        )
        is_first_run = len(result.data) == 0
    except Exception:
        is_first_run = False

    ocp_articles = [
        enrich_with_cve_tags(a)
        for a in fetch_ocp_version_updates(client, seed_only=is_first_run)
    ]
    if is_first_run:
        print("OCP versions: seeded table, no articles generated")

    # Lifecycle dates onto the rows the OCP stage just wrote. Has its own
    # guard: nothing here may prevent the article upsert further down.
    try:
        lifecycle_updates = fetch_ocp_lifecycles(client)
    except Exception as e:
        lifecycle_updates = 0
        print(f"OCP lifecycle sync failed: {e}")
    print(f"OCP lifecycle rows updated: {lifecycle_updates}")

    try:
        result = (
            client.client.table("operator_versions")
            .select("id")
            .limit(1)
            .execute()
        )
        operators_first_run = len(result.data) == 0
    except Exception:
        operators_first_run = False

    operator_articles = [
        enrich_with_cve_tags(a)
        for a in fetch_operator_lifecycles(
            client, seed_only=operators_first_run
        )
    ]
    if operators_first_run:
        print("Operator life cycles: seeded table, no articles generated")

    all_articles = (
        rss_articles
        + github_articles
        + ocp_articles
        + operator_articles
    )

    # User custom RSS sources (Phase 6 — Pro users)
    user_sources = fetch_user_sources(client.client)
    user_articles_total = 0
    for user_source in user_sources:
        user_articles = [
            enrich_with_cve_tags(a)
            for a in fetch_articles_for_source(user_source)
        ]
        if user_articles:
            update_source_error(client.client, user_source.source_id, None)
            all_articles.extend(user_articles)
            user_articles_total += len(user_articles)
        else:
            update_source_error(
                client.client,
                user_source.source_id,
                "No articles fetched — check the feed URL",
            )

    # VEX CVE catalogue (phase9 tables): no articles, no pushes. Its own
    # guard, like the lifecycle sync: a failure here must never block the
    # article upsert below, and its budget (12 min / 1.5 GB) bounds the delay.
    try:
        sync_vex(client.client)
    except Exception as e:
        print(f"VEX sync failed: {e}")

    # VEX announcements: newly eligible cve_records rows become Articles and
    # join the same pipeline (upsert, notified ledger, severity routing,
    # alert rules, digest). Own guard: a failure never blocks the upsert.
    announce_now = datetime.now(timezone.utc)
    vex_articles: list[Article] = []
    announce_stats: dict = {}
    try:
        vex_articles = articles_from_records(
            select_announcements(
                client.client, announce_now, stats=announce_stats
            )
        )
    except Exception as e:
        vex_articles = []
        print(f"VEX announcements failed: {e}")
    print(
        f"VEX announcements: {len(vex_articles)} "
        f"(capped: {'yes' if announce_stats.get('capped') else 'no'})"
    )
    all_articles, displaced = merge_vex_articles(all_articles, vex_articles)
    print(
        f"VEX url overlap: {len(displaced)} article(s) replaced by the VEX "
        "version"
    )

    print(f"RSS articles: {len(rss_articles)}")
    print(f"GitHub release articles: {len(github_articles)}")
    print(f"OCP version update articles: {len(ocp_articles)}")
    print(f"Operator lifecycle articles: {len(operator_articles)}")
    print(
        f"User RSS articles: {user_articles_total} "
        f"(from {len(user_sources)} user feed(s))"
    )
    tagged_cve_count = sum(1 for a in all_articles if "cve" in a.tags)
    print(f"Articles with CVE tags: {tagged_cve_count}")
    print(f"Total: {len(all_articles)}")

    # Score any cve-tagged article the regex path minted without one (Istio
    # bulletins, blog mentions), and drop rejected CVE records — BEFORE the
    # upsert, so an unscored or withdrawn CVE never reaches the feed. Reads
    # cve_records, then the article's own stored row, before any API call,
    # so a steady-state run makes ~0 API calls.
    all_articles, dropped = enrich_articles(all_articles, client)
    if dropped:
        print(f"Dropped {len(dropped)} rejected CVE record(s)")

    # Read before the upserts, because a VEX article must wait if this fails:
    # once upserted and announced, no later run would push it.
    cache = NotifiedCache(client)
    flags_loaded = cache.load({a.url for a in all_articles})
    if not flags_loaded:
        print(
            "Notified flags not loaded: no CVE, release or alert rule pushes "
            "in this run"
        )

    # A dry run writes nothing new: VEX articles are reported, not upserted.
    hold_vex = dry_run_push or not flags_loaded
    vex_urls = {a.url for a in vex_articles}
    unpushed_before = stored_unpushed_urls(client, vex_urls)
    upserted_urls: set[str] = set()
    for article in all_articles:
        if hold_vex and article.url in vex_urls:
            continue
        if client.upsert_article(article):
            upserted_urls.add(article.url)

    # Only after the upserts: announced_at is the "this CVE has an article"
    # ledger, so it must never get ahead of the article it records.
    announce_upserted(
        client,
        [a for a in all_articles if a.url in vex_urls],
        upserted_urls,
        announce_now,
        dry_run=dry_run_push,
    )

    if dry_run_push and not flags_loaded:
        return  # nothing to report: a real run would send nothing

    fcm = FCMSender()

    # A custom feed entry or an ordinary article with the same url may have
    # marked a VEX url notified, with no topic push. The public announcement
    # is still new then. Each CVE is announced once, so this can't repeat; a
    # failed upsert is announced again next run, so it waits for that.
    announce_anyway = (
        unpushed_before if dry_run_push else unpushed_before & upserted_urls
    )

    def is_new(article: Article) -> bool:
        return article.url in announce_anyway or not cache.is_notified(
            article.url
        )

    # Snapshot of all newly-arrived articles for this run, taken BEFORE
    # mark_notified runs below so custom alert rules can match anything
    # new — not just CVE/release tagged items.
    new_articles = [a for a in all_articles if is_new(a)]

    new_cves = [a for a in all_articles if "cve" in a.tags and is_new(a)]
    new_releases = [
        a for a in all_articles if "release" in a.tags and is_new(a)
    ]

    # Topics are public, so only curated articles are sent and counted.
    curated_releases = curated_only(new_releases)
    cve_count = len(curated_only(new_cves))
    release_count = len(curated_releases)

    if dry_run_push:
        _report_dry_run(
            all_articles,
            new_cves,
            fcm,
            cache,
            vex_articles=[a for a in all_articles if a.url in vex_urls],
        )
        return

    push_cve_alerts(new_cves, fcm, cache)

    if cve_count > 0 and release_count > 0:
        time.sleep(1)

    if release_count == 1:
        article = curated_releases[0]
        fcm.send_release_alert(
            title=article.title,
            url=article.url,
        )
    elif release_count > 1:
        first = curated_releases[0]
        fcm.send_to_topic(
            topic="releases",
            title=f"🚀 {release_count} New Releases",
            body=first.title[:100],
            data={"type": "release_batch", "count": release_count},
        )

    # The private ones too, so they don't come back as new.
    cache.mark_notified([a.url for a in new_releases])

    print(f"Notified: {cve_count} CVEs, {release_count} releases")

    # --- Custom alert rules (Pro users) ---
    # An article whose upsert failed may have no row to mark, so a rule would
    # fire for it every run. It waits until it is stored.
    rule_articles = [a for a in new_articles if a.url in upserted_urls]
    rules_loaded = True
    try:
        rules = fetch_active_rules(client.client)
    except Exception as e:
        print(f"[alert_rules] failed to fetch rules: {type(e).__name__}")
        rules = []
        rules_loaded = False

    if rules and rule_articles:
        custom_pushes = 0
        # The same url can come from a curated source and a custom feed.
        fired: set[tuple[str, str]] = set()
        for article in rule_articles:
            try:
                for rule in rules:
                    if (rule.rule_id, article.url) in fired:
                        continue
                    if not article_matches_rule(article, rule):
                        continue
                    fired.add((rule.rule_id, article.url))
                    body = (article.summary or "")[:120]
                    for token in rule.fcm_tokens:
                        result = fcm.send_to_token(
                            token=token,
                            title=f"[{rule.name}] {article.title}",
                            body=body,
                            data={
                                "url": article.url,
                                "rule_id": rule.rule_id,
                            },
                        )
                        if result is TokenSendResult.SENT:
                            custom_pushes += 1
                        elif result is TokenSendResult.TOKEN_GONE:
                            fcm.prune_stale_token(client.client, token)
            except Exception as e:
                # Only the type, for a curated article too: the error can
                # also quote a user's rule.
                print(
                    "[alert_rules] error matching article "
                    f"{article.log_url}: {type(e).__name__}"
                )
        print(
            f"Custom rule pushes: {custom_pushes} "
            f"({len(rules)} rules x {len(rule_articles)} new articles)"
        )

    # Every tag, and also without any rule: a rule added later must not fire
    # for old articles. If the rules didn't load, the articles stay new.
    if rules_loaded:
        cache.mark_notified(
            a.url for a in rule_articles if not cache.is_notified(a.url)
        )

    print("Generating AI daily digest...")
    digest_gen = DigestGenerator(client)
    digest = digest_gen.generate()
    if digest:
        print("=== TODAY'S DIGEST ===")
        print(digest)
        print("=== END DIGEST ===")
        fcm.send_to_topic(
            topic="all",
            title="🔴 ShiftFeed Daily Briefing",
            body="Your OpenShift intelligence digest is ready. Tap to read.",
            data={"type": "digest"},
        )

    # Stage 5: Personalised digests (Pro users with scheduled delivery)
    run_personal_digests(client, fcm)

    print(f"=== Scraper finished === {datetime.now(timezone.utc).isoformat()}")


def crash_report(exc: BaseException) -> str:
    """Where and why a run crashed, for the public logs.

    Exception types and traceback lines, never a message: a crash can come
    from any stage, and a message can quote private data. The source lines
    are the repo's own code and hold no runtime values.
    """
    lines: list[str] = []
    seen: set[int] = set()
    current: BaseException | None = exc
    while current is not None and id(current) not in seen:
        seen.add(id(current))
        name = f"{type(current).__module__}.{type(current).__qualname__}"
        lines.append(f"{'Caused by' if lines else 'Scraper crashed'}: {name}")
        for frame in traceback.extract_tb(current.__traceback__):
            lines.append(
                f"  {frame.filename}:{frame.lineno} in {frame.name}: "
                f"{frame.line}"
            )
        if current.__cause__ is not None:
            current = current.__cause__
        elif current.__suppress_context__:
            current = None
        else:
            current = current.__context__
    lines.append("Messages are left out, because these logs are public.")
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(prog="scraper.main")
    parser.add_argument(
        "--dry-run-push",
        action="store_true",
        help=(
            "Fetch and upsert as normal, then report what the CVE push "
            "stage WOULD send (topic + CVE id + severity) without calling "
            "Firebase or touching the notified ledger. VEX announcements "
            "are reported but not upserted, and announced_at is not set. "
            "Skips the release, alert-rule and digest stages."
        ),
    )
    args = parser.parse_args()
    try:
        main(dry_run_push=args.dry_run_push)
    except Exception as exc:
        print(crash_report(exc))
        sys.exit(1)
