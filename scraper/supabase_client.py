import logging
import os

from dotenv import load_dotenv

load_dotenv()

from supabase import Client, create_client

from scraper.models import Article

_logger = logging.getLogger(__name__)


class SupabaseClient:
    def __init__(self) -> None:
        url = os.environ["SUPABASE_URL"]
        key = os.environ["SUPABASE_SECRET_KEY"]
        self._client: Client = create_client(url, key)

    @property
    def client(self) -> Client:
        return self._client

    def upsert_article(self, article: Article) -> bool:
        """Upserts one article (ON CONFLICT url). Never raises.

        Returns True if the write succeeded. main() uses that to stamp
        ``cve_records.announced_at`` only for VEX articles that landed.
        """
        try:
            row = article.to_dict()
            (
                self._client.table("articles")
                .upsert(row, on_conflict="url")
                .execute()
            )
            print(f"Saved: {article.title}")
            return True
        except Exception:
            _logger.exception("Failed to upsert article")
            return False

    def upsert_cve_alert(
        self,
        cve_id: str,
        title: str,
        article_url: str,
        cvss: float | None = None,
        severity: str | None = None,
    ) -> None:
        """Upsert a cve_alerts row.

        ``cvss`` requires the column added by::

            alter table cve_alerts add column if not exists cvss numeric(3,1);

        ``severity`` has always existed on the table but was never written
        until CVE enrichment landed, which is why it is NULL on every row
        predating it. Both are omitted from the payload when None so an
        upsert can never blank out a score a previous run resolved.
        """
        try:
            row: dict[str, object] = {
                "cve_id": cve_id,
                "title": title,
                "article_url": article_url,
            }
            if cvss is not None:
                row["cvss"] = cvss
            if severity is not None:
                row["severity"] = severity
            (
                self._client.table("cve_alerts")
                .upsert(row, on_conflict="cve_id")
                .execute()
            )
            print(f"CVE Alert: {cve_id}")
        except Exception:
            _logger.exception("Failed to upsert CVE alert %s", cve_id)
