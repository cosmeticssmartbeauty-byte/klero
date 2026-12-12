import logging
import re

import httpx
from fastapi import APIRouter, Header, HTTPException
from postgrest.exceptions import APIError
from pydantic import BaseModel

from billing import get_current_user, get_supabase_client

learning_router = APIRouter(
    prefix="/api/v1/learning",
    tags=["Self-Learning"],
)
logger = logging.getLogger(__name__)


def anonymize_legal_text(text: str) -> str:
    """Usuwa dane wrażliwe przed zapisaniem wzorca."""
    text = re.sub(r"\b\d{11}\b", "[PESEL]", text)
    text = re.sub(r"\b\d{3}[-\s]?\d{3}[-\s]?\d{2}[-\s]?\d{2}\b", "[NIP]", text)
    text = re.sub(r"\b\d{2}-\d{3}\b", "[KOD_POCZTOWY]", text)
    text = re.sub(r"\b\d{2}\.\d{2}\.\d{4}\b", "[DATA]", text)
    text = re.sub(
        r"\b\d[\d\s,.]*\s?(zł|PLN|EUR)\b",
        "[KWOTA]",
        text,
        flags=re.IGNORECASE,
    )
    return text.strip()


def normalize_document_category(category: str) -> str:
    """Maps common sender names to the canonical learned-pattern categories."""
    normalized = re.sub(r"\s+", " ", category).strip()
    lowered = normalized.casefold()

    if "zus" in lowered or "zakład ubezpieczeń społecznych" in lowered:
        return "ZUS"
    if lowered == "us" or "urząd skarbowy" in lowered:
        return "US"
    if "windykac" in lowered:
        return "Windykacja"
    if "sąd" in lowered:
        return "Sąd"
    if "reklamac" in lowered:
        return "Reklamacja"
    return normalized or "Ogólne"


def fetch_best_patterns(category: str, tone: str, limit: int = 3) -> str:
    """Pobiera najwyżej ocenione zanonimizowane wzorce dla kategorii pisma."""
    try:
        response = (
            get_supabase_client()
            .table("ai_learned_patterns")
            .select("anonymized_issue, winning_argument")
            .eq("document_category", normalize_document_category(category))
            .eq("tone", tone)
            .gte("rating_score", 2)
            .order("rating_score", desc=True)
            .limit(limit)
            .execute()
        )
    except (APIError, HTTPException, httpx.HTTPError) as exc:
        logger.warning(
            "Could not fetch learned patterns (%s).",
            type(exc).__name__,
        )
        return ""

    if not response.data:
        return ""

    examples = "\n\nZWERYFIKOWANE WZORCE Z POPRZEDNICH SPRAW (WYKORZYSTAJ TĘ LOGIKĘ):\n"
    for idx, row in enumerate(response.data, 1):
        examples += (
            f"Przykład {idx}:\n"
            f"- Sytuacja: {row['anonymized_issue']}\n"
            f"- Skuteczna argumentacja: {row['winning_argument']}\n"
        )
    return examples


class FeedbackPayload(BaseModel):
    document_category: str
    tone: str
    issue_summary: str
    final_response_text: str
    is_positive: bool


@learning_router.post("/feedback")
async def submit_analysis_feedback(
    payload: FeedbackPayload,
    authorization: str | None = Header(default=None),
):
    """Zapisuje pozytywną ocenę jako zanonimizowany wzorzec."""
    await get_current_user(authorization)

    if not payload.is_positive:
        return {"status": "noted_for_review"}

    clean_issue = anonymize_legal_text(payload.issue_summary)[:500]
    clean_argument = anonymize_legal_text(payload.final_response_text)[:1500]

    (
        get_supabase_client()
        .rpc(
            "record_ai_learned_pattern_feedback",
            {
                "p_document_category": normalize_document_category(
                    payload.document_category
                ),
                "p_tone": payload.tone,
                "p_anonymized_issue": clean_issue,
                "p_winning_argument": clean_argument,
            },
        )
        .execute()
    )

    return {"status": "pattern_learned"}
