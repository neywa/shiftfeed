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
            print(f"Saved: {article.log_title}")
            return True
        except Exception as e:
            if article.submitted_by is None:
                _logger.exception("Failed to upsert article")
            else:
                # A Postgres error can quote the row, so only its type.
                _logger.error(
                    "Failed to upsert private article (%s)", type(e).__name__
                )
            return False
