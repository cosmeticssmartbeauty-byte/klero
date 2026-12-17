from fastapi import APIRouter, Header, HTTPException
from pydantic import BaseModel

from billing import get_current_user

learning_router = APIRouter(
    prefix="/api/v1/learning",
    tags=["Self-Learning"],
)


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
    await get_current_user(authorization)
    raise HTTPException(
        status_code=503,
        detail="Ocenianie analiz jest tymczasowo niedostępne.",
    )
