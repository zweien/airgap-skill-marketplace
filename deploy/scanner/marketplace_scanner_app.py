"""Serve SkillHub's scanner with the marketplace ZIP entry limit."""

from skillhub_scanner_app import app as app
from skill_scanner.api import router

if not isinstance(getattr(router, "MAX_ZIP_ENTRIES", None), int):
    raise RuntimeError("The Skill Scanner image does not expose a ZIP entry limit")

router.MAX_ZIP_ENTRIES = 20_000
