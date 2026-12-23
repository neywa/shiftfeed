from dataclasses import dataclass
from datetime import datetime


@dataclass
class Article:
    title: str
    url: str
    source: str
    tags: list[str]
    summary: str | None
    published_at: datetime | None
    # Set by Phase 6 user-RSS ingestion to scope the article to the
    # owning Pro user. None = global/curated article visible to everyone.
    submitted_by: str | None = None

    # The repo is public, so its Actions logs are too. Log lines use these,
    # never `title` / `url`: a private feed's url can hold an access token.
    @property
    def log_title(self) -> str:
        return self.title if self.submitted_by is None else "<private>"

    @property
    def log_url(self) -> str:
        return self.url if self.submitted_by is None else "<private>"

    def to_dict(self) -> dict[str, object]:
        return {
            "title": self.title,
            "url": self.url,
            "source": self.source,
            "tags": self.tags,
            "summary": self.summary,
            "published_at": (
                self.published_at.isoformat() if self.published_at is not None else None
            ),
            "submitted_by": self.submitted_by,
        }
