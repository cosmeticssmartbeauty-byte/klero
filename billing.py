import hmac
import logging
import math
import os
from datetime import datetime, timezone
from typing import Any, Literal
from uuid import UUID, uuid4

import httpx
import stripe
from fastapi import APIRouter, Header, HTTPException, Query, Request, Response
from dotenv import load_dotenv
from postgrest.exceptions import APIError
from supabase_auth.errors import AuthApiError, AuthError, AuthRetryableError
from pydantic import BaseModel, Field
from supabase import Client, create_client

load_dotenv(dotenv_path=os.path.join(os.path.dirname(__file__), ".env"))

SUPABASE_URL = os.getenv("SUPABASE_URL", "")
SUPABASE_SERVICE_KEY = os.getenv("SUPABASE_SECRET_KEY") or os.getenv(
    "SUPABASE_SERVICE_ROLE_KEY", ""
)
REVENUECAT_SECRET = os.getenv("REVENUECAT_WEBHOOK_SECRET", "")
STRIPE_WEBHOOK_SECRET = os.getenv("STRIPE_WEBHOOK_SECRET", "")
STRIPE_DOCX_REFUND_EVENTS = {
    "refund.created",
    "refund.updated",
    "refund.failed",
}
STRIPE_ENTERPRISE_PRICE_ID = os.getenv("STRIPE_ENTERPRISE_PRICE_ID", "")
ADMIN_STATS_SECRET = os.getenv("ADMIN_STATS_SECRET", "").strip()
BILLING_RECONCILIATION_ADMIN_SECRET = os.getenv(
    "BILLING_RECONCILIATION_ADMIN_SECRET", ""
).strip()
stripe.api_key = os.getenv("STRIPE_SECRET_KEY", "")

billing_router = APIRouter(prefix="/api/v1", tags=["Auth & Billing"])
_supabase: Client | None = None
logger = logging.getLogger(__name__)

STANDARD_PROMO_START = datetime(2026, 12, 11, 23, tzinfo=timezone.utc)
STANDARD_PROMO_END = datetime(2027, 6, 11, 22, tzinfo=timezone.utc)

REVENUECAT_STANDARD_PRODUCTS = {
    "klero_std_1m": "std_1m",
    "klero_std_3m": "std_3m",
    "klero_std_6m": "std_6m",
    "klero_std_12m": "std_12m",
}


def standard_promotion_active(now: datetime | None = None) -> bool:
    current = now if now is not None else datetime.now(timezone.utc)
    if current.tzinfo is None or current.utcoffset() is None:
        raise ValueError("Promotion time must include a timezone.")
    return STANDARD_PROMO_START <= current < STANDARD_PROMO_END


class AccountTypeUpdate(BaseModel):
    account_type: Literal["individual", "business"]


class DocxReconciliationResolution(BaseModel):
    operator: str = Field(min_length=2, max_length=80)
    note: str = Field(min_length=10, max_length=1000)


def get_supabase_client() -> Client:
    global _supabase
    if _supabase is None:
        if not SUPABASE_URL or not SUPABASE_SERVICE_KEY:
            raise HTTPException(
                status_code=503,
                detail="Integracja Supabase nie jest skonfigurowana.",
            )
        _supabase = create_client(SUPABASE_URL, SUPABASE_SERVICE_KEY)
    return _supabase


def log_business_event(
    event_name: str,
    user_id: str | None = None,
    revenue_pln: float | None = None,
    api_cost_pln: float | None = None,
    meta: dict[str, Any] | None = None,
    source_key: str | None = None,
    is_recurring: bool = False,
) -> bool:
    """Best-effort event logging; analytics outages do not block product flows."""
    for field_name, amount in (
        ("revenue_pln", revenue_pln),
        ("estimated_api_cost_pln", api_cost_pln),
    ):
        if amount is not None and (
            not math.isfinite(amount) or amount < 0
        ):
            raise ValueError(f"{field_name} must be a finite non-negative number.")

    payload = {
        "source_key": source_key or str(uuid4()),
        "user_id": user_id,
        "event_name": event_name,
        "revenue_pln": revenue_pln,
        "estimated_api_cost_pln": api_cost_pln,
        "is_recurring": is_recurring,
        "metadata": meta or {},
    }

    try:
        (
            get_supabase_client()
            .table("analytics_events")
            .upsert(
                payload,
                on_conflict="source_key",
                ignore_duplicates=True,
            )
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        logger.warning(
            "Could not record analytics event %s (%s).",
            event_name,
            type(exc).__name__,
        )
        return False
    return True


async def get_current_user(authorization: str | None = Header(default=None)) -> Any:
    """Validate a Supabase Auth access token sent by the Flutter app."""
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=401,
            detail="Brak autoryzacji (wymagany token Bearer).",
        )

    token = authorization.removeprefix("Bearer ").strip()
    if not token or " " in token:
        raise HTTPException(status_code=401, detail="Nieprawidłowy token Bearer.")

    try:
        user_response = get_supabase_client().auth.get_user(token)
    except AuthApiError as exc:
        raise HTTPException(
            status_code=401,
            detail="Nieprawidłowy lub wygasły token.",
        ) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się połączyć z usługą autoryzacji.",
        ) from exc

    if not user_response or not user_response.user:
        raise HTTPException(status_code=401, detail="Nieprawidłowy lub wygasły token.")
    return user_response.user


def check_and_consume_credit(user_id: str) -> bool:
    """Atomically consume an analysis credit through the Supabase RPC."""
    result = (
        get_supabase_client()
        .rpc("consume_analysis_credit", {"p_user_id": user_id})
        .execute()
    )
    return result.data is True


def _validate_quota_result(
    payload: Any,
    action: Literal["analysis", "docx"],
) -> dict[str, Any]:
    if not isinstance(payload, dict):
        raise HTTPException(
            status_code=500,
            detail="Nieprawidłowa odpowiedź serwera limitów.",
        )

    if payload.get("allowed") is True:
        if (
            payload.get("plan") not in {
                "free", "standard", "enterprise", "legacy_credit",
                "legacy_lifetime", "legacy_unlimited",
            }
            or not isinstance(payload.get("period"), str)
            or (
                payload.get("plan") not in {"enterprise", "legacy_unlimited"}
                and not isinstance(payload.get("reservation_id"), str)
            )
        ):
            raise HTTPException(
                status_code=500,
                detail="Nieprawidłowa odpowiedź serwera limitów.",
            )
        return payload

    reason = payload.get("reason")
    if reason == "profile_not_found":
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu.")
    if reason == "invalid_action":
        raise HTTPException(status_code=400, detail="Nieprawidłowa akcja.")
    if reason == "docx_integrity_error":
        logger.error("DOCX credit balance does not match tracked purchases.")
        raise HTTPException(status_code=503, detail="Saldo DOCX wymaga sprawdzenia.")
    if reason == "docx_payment_required":
        raise HTTPException(
            status_code=402,
            detail="DOCX_PAYMENT_REQUIRED",
        )
    if reason == "quota_exceeded":
        raise HTTPException(
            status_code=402,
            detail=(
                "DOCX_QUOTA_EXCEEDED"
                if action == "docx"
                else "Wykorzystano miesięczny limit."
            ),
        )

    raise HTTPException(
        status_code=500,
        detail="Nie udało się sprawdzić limitu.",
    )


def consume_quota(user_id: str, action: Literal["analysis", "docx"]) -> dict[str, Any]:
    """Atomically reserve quota for an analysis or DOCX download."""
    try:
        result = (
            get_supabase_client()
            .rpc(
                "consume_quota",
                {
                    "p_user_id": user_id,
                    "p_action": action,
                },
            )
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się sprawdzić limitu.",
        ) from exc

    return _validate_quota_result(result.data, action)


def reserve_docx_draft(user_id: str) -> dict[str, Any]:
    """Reserve one DOCX entitlement for a draft, expiring after 60 minutes."""
    try:
        result = (
            get_supabase_client()
            .rpc("reserve_docx_draft", {"p_user_id": user_id})
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się zarezerwować limitu DOCX.",
        ) from exc

    return _validate_quota_result(result.data, "docx")


def release_quota(
    user_id: str,
    action: Literal["analysis", "docx"],
    plan: Literal[
        "free", "standard", "enterprise", "legacy_credit",
        "legacy_lifetime", "legacy_unlimited",
    ],
    period: str,
    reservation_id: str | None = None,
) -> bool:
    """Release a previously reserved quota after a failed operation."""
    try:
        result = (
            get_supabase_client()
            .rpc(
                "release_quota",
                {
                    "p_user_id": user_id,
                    "p_action": action,
                    "p_plan": plan,
                    "p_period": period,
                    "p_reservation_id": reservation_id,
                },
            )
            .execute()
        )
    except (HTTPException, APIError, httpx.HTTPError) as exc:
        logger.error(
            "Could not release quota reservation for user %s (%s).",
            user_id,
            type(exc).__name__,
        )
        return False

    payload = result.data
    if not isinstance(payload, dict) or payload.get("released") is not True:
        logger.error("Quota release returned an invalid response for user %s.", user_id)
        return False
    return True


def complete_docx_reservation(user_id: str, reservation_id: str) -> None:
    """Finalize a pending DOCX draft reservation after successful export."""
    try:
        result = (
            get_supabase_client()
            .rpc(
                "complete_docx_reservation",
                {
                    "p_user_id": user_id,
                    "p_reservation_id": reservation_id,
                },
            )
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się potwierdzić pobrania DOCX.",
        ) from exc

    payload = result.data
    if isinstance(payload, dict) and payload.get("completed") is True:
        return
    if isinstance(payload, dict) and payload.get("reason") == "expired":
        raise HTTPException(
            status_code=409,
            detail="DOCX_RESERVATION_EXPIRED",
        )
    if isinstance(payload, dict) and payload.get("reason") == "already_completed":
        raise HTTPException(
            status_code=409,
            detail="DOCX_RESERVATION_ALREADY_USED",
        )
    raise HTTPException(
        status_code=409,
        detail="DOCX_RESERVATION_INVALID",
    )


def _apply_billing_event(
    *,
    provider: str,
    event_id: str,
    user_id: str,
    paid_credits: int = 0,
    is_pro: bool | None = None,
    pro_expires_at: str | None = None,
    is_lifetime: bool | None = None,
    is_enterprise: bool | None = None,
    enterprise_expires_at: str | None = None,
    enterprise_trial_used: bool | None = None,
    analytics_event_name: str | None = None,
    analytics_revenue_pln: float | None = None,
    analytics_recurring: bool = False,
    analytics_metadata: dict[str, Any] | None = None,
) -> bool:
    result = (
        get_supabase_client()
        .rpc(
            "apply_billing_event",
            {
                "p_provider": provider,
                "p_event_id": event_id,
                "p_user_id": user_id,
                "p_paid_credits": paid_credits,
                "p_is_pro": is_pro,
                "p_pro_expires_at": pro_expires_at,
                "p_is_lifetime": is_lifetime,
                "p_is_enterprise": is_enterprise,
                "p_enterprise_expires_at": enterprise_expires_at,
                "p_enterprise_trial_used": enterprise_trial_used,
            },
        )
        .execute()
    )
    applied = result.data is True
    if applied and analytics_event_name is not None:
        log_business_event(
            event_name=analytics_event_name,
            user_id=user_id,
            revenue_pln=analytics_revenue_pln,
            meta={"provider": provider, **(analytics_metadata or {})},
            source_key=f"{provider}:{event_id}",
            is_recurring=analytics_recurring,
        )
    return applied


def _required_user_uuid(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    try:
        return str(UUID(value))
    except ValueError:
        return None


def _required_event_id(value: Any) -> str:
    if not isinstance(value, str) or not value.strip():
        raise HTTPException(status_code=400, detail="Brak identyfikatora zdarzenia.")
    return value.strip()


def _queue_revenuecat_reconciliation(event: dict[str, Any]) -> bool:
    event_id = _required_event_id(event.get("id"))
    event_type = event.get("type")
    details = {
        key: event[key]
        for key in (
            "app_user_id", "transferred_from", "transferred_to",
            "product_id", "new_product_id", "environment", "store",
            "transaction_id", "original_transaction_id", "event_timestamp_ms",
            "purchased_at_ms", "cancel_reason",
        )
        if key in event
    }
    try:
        result = get_supabase_client().rpc(
            "queue_revenuecat_reconciliation",
            {"p_event_id": event_id, "p_event_type": event_type, "p_details": details},
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not persist RevenueCat event for reconciliation.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zapisać zdarzenia do wyjaśnienia."
        ) from exc
    if not isinstance(result.data, str) or result.data not in {
        "queued", "duplicate", "resolved"
    }:
        logger.error("RevenueCat reconciliation event was rejected by the database.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zapisać zdarzenia do wyjaśnienia."
        )
    return result.data == "resolved"


def _queue_stripe_enterprise_reconciliation(event: dict[str, Any]) -> bool:
    event_type = event["type"]
    item = event["data"]["object"]
    metadata = item.get("metadata") or {}
    subscription = (
        item.get("subscription")
        if event_type == "checkout.session.completed"
        else item.get("id")
    )
    customer = item.get("customer")
    details = {
        "subscription_id": subscription if isinstance(subscription, str) else None,
        "customer_id": customer if isinstance(customer, str) else None,
        "user_id": metadata.get("user_id"),
        "client_reference_id": item.get("client_reference_id"),
        "trial_applied": metadata.get("trial_applied"),
        "subscription_status": item.get("status"),
        "current_period_end": item.get("current_period_end"),
        "event_created": event.get("created"),
        "livemode": event.get("livemode"),
    }
    try:
        result = get_supabase_client().rpc(
            "queue_stripe_enterprise_reconciliation",
            {
                "p_event_id": _required_event_id(event.get("id")),
                "p_event_type": event_type,
                "p_details": details,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not persist Stripe Enterprise event for reconciliation.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zapisać zdarzenia Stripe."
        ) from exc
    if not isinstance(result.data, str) or result.data not in {
        "queued", "duplicate", "resolved"
    }:
        logger.error("Stripe Enterprise reconciliation event was rejected.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zapisać zdarzenia Stripe."
        )
    return result.data == "resolved"


def _queue_stripe_docx_reconciliation(
    event_id: str,
    event_type: str,
    details: dict[str, Any],
) -> bool:
    try:
        result = get_supabase_client().rpc(
            "queue_stripe_docx_reconciliation",
            {
                "p_event_id": event_id,
                "p_event_type": event_type,
                "p_details": details,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not persist Stripe DOCX reconciliation event.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zapisać zdarzenia Stripe."
        ) from exc
    if not isinstance(result.data, str) or result.data not in {
        "queued", "duplicate", "resolved"
    }:
        logger.error("Stripe DOCX reconciliation event was rejected.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zapisać zdarzenia Stripe."
        )
    return True


def _stripe_subscription_period_end(subscription: dict[str, Any]) -> float | None:
    candidates = [subscription.get("current_period_end")]
    items = subscription.get("items") or {}
    candidates.extend(
        item.get("current_period_end")
        for item in items.get("data", [])
        if isinstance(item, dict)
    )
    timestamps = [
        float(value)
        for value in candidates
        if isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value)
    ]
    return max(timestamps) if timestamps else None


def _sync_stripe_enterprise_subscription(event: dict[str, Any]) -> bool:
    event_type = event.get("type")
    item = event.get("data", {}).get("object", {})
    metadata = item.get("metadata") or {}
    if metadata.get("plan_type") != "enterprise":
        return False

    subscription_id = (
        item.get("subscription")
        if event_type == "checkout.session.completed"
        else item.get("id")
    )
    if not isinstance(subscription_id, str) or not subscription_id:
        if _queue_stripe_enterprise_reconciliation(event):
            return True
        raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")

    try:
        retrieved = stripe.Subscription.retrieve(subscription_id)
    except stripe.error.StripeError as exc:
        logger.error("Could not retrieve the current Stripe Enterprise subscription.")
        raise HTTPException(
            status_code=503,
            detail="Nie udało się pobrać stanu subskrypcji Stripe.",
        ) from exc

    subscription = (
        retrieved.to_dict_recursive()
        if hasattr(retrieved, "to_dict_recursive")
        else dict(retrieved)
    )
    subscription_metadata = subscription.get("metadata") or {}
    if subscription_metadata.get("plan_type") != "enterprise":
        if _queue_stripe_enterprise_reconciliation(event):
            return True
        raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")

    user_id = _required_user_uuid(
        subscription_metadata.get("user_id")
        or (item.get("client_reference_id") if event_type == "checkout.session.completed" else None)
    )
    status = subscription.get("status")
    period_end = _stripe_subscription_period_end(subscription)
    if not user_id or (
        status in {"active", "trialing", "canceled"} and period_end is None
    ):
        if _queue_stripe_enterprise_reconciliation(event):
            return True
        raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")

    if status in {"past_due", "unpaid", "incomplete"}:
        return True

    trial_applied = str(subscription_metadata.get("trial_applied", "")).lower() == "true"
    if status in {"active", "trialing", "canceled"}:
        try:
            expiration = datetime.fromtimestamp(
                period_end,
                tz=timezone.utc,
            ).isoformat()
        except (OverflowError, OSError, ValueError) as exc:
            if _queue_stripe_enterprise_reconciliation(event):
                return True
            raise HTTPException(
                status_code=503,
                detail="Zdarzenie Stripe wymaga wyjaśnienia.",
            ) from exc
        is_active = (
            status != "canceled"
            or period_end > datetime.now(timezone.utc).timestamp()
        )
        _apply_billing_event(
            provider="stripe",
            event_id=_required_event_id(event.get("id")),
            user_id=user_id,
            is_enterprise=is_active,
            enterprise_expires_at=expiration,
            enterprise_trial_used=True if trial_applied else None,
        )
        return True

    if status == "incomplete_expired":
        _apply_billing_event(
            provider="stripe",
            event_id=_required_event_id(event.get("id")),
            user_id=user_id,
            is_enterprise=False,
            enterprise_expires_at=None,
        )
        return True

    if _queue_stripe_enterprise_reconciliation(event):
        return True
    raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")


def _reconcile_revenuecat_docx_refund(event: dict[str, Any]) -> bool:
    if os.getenv("REVENUECAT_DOCX_PURCHASE_ENABLED", "").lower() != "true":
        return False
    event_type = event.get("type")
    if event_type == "CANCELLATION":
        if event.get("cancel_reason") != "CUSTOMER_SUPPORT":
            return False
        rpc_name = "refund_unused_revenuecat_docx"
    elif event_type == "REFUND_REVERSED":
        rpc_name = "restore_reversed_revenuecat_docx"
    else:
        return False
    expected_environment = os.getenv("REVENUECAT_DOCX_ENVIRONMENT", "").strip().upper()
    if (
        expected_environment not in {"SANDBOX", "PRODUCTION"}
        or event.get("environment") != expected_environment
        or event.get("store") not in ("APP_STORE", "PLAY_STORE", "TEST_STORE")
        or (event.get("store") == "TEST_STORE" and expected_environment != "SANDBOX")
    ):
        return False
    user_id = _required_user_uuid(event.get("app_user_id"))
    if user_id is None:
        return False
    try:
        result = get_supabase_client().rpc(
            rpc_name,
            {"p_event_id": _required_event_id(event.get("id")), "p_user_id": user_id},
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not reconcile RevenueCat DOCX refund.")
        raise HTTPException(
            status_code=503, detail="Nie udało się rozliczyć zwrotu DOCX."
        ) from exc
    if result.data == "manual":
        return False
    if result.data in ("applied", "resolved"):
        return True
    logger.error("RevenueCat DOCX refund was rejected by the database.")
    raise HTTPException(status_code=503, detail="Nie udało się rozliczyć zwrotu DOCX.")


def _record_revenuecat_docx_purchase(event: dict[str, Any]) -> str:
    if os.getenv("REVENUECAT_DOCX_PURCHASE_ENABLED", "").lower() != "true":
        raise HTTPException(status_code=503, detail="Zakup DOCX jest wyłączony.")
    if event.get("type") != "NON_RENEWING_PURCHASE":
        logger.error("RevenueCat DOCX event requires manual reconciliation.")
        raise HTTPException(
            status_code=503,
            detail="Zdarzenie DOCX wymaga uzgodnienia rozliczenia.",
        )
    expected_environment = os.getenv("REVENUECAT_DOCX_ENVIRONMENT", "").strip().upper()
    if expected_environment not in {"PRODUCTION", "SANDBOX"}:
        raise HTTPException(status_code=503, detail="Brak konfiguracji środowiska DOCX.")
    environment = event.get("environment")
    store = event.get("store")
    if environment != expected_environment:
        raise HTTPException(status_code=503, detail="Nieprawidłowe środowisko zakupu DOCX.")
    if store not in ("APP_STORE", "PLAY_STORE", "TEST_STORE") or (
        store == "TEST_STORE" and environment != "SANDBOX"
    ):
        raise HTTPException(status_code=400, detail="Nieprawidłowy sklep zakupu DOCX.")
    user_id = _required_user_uuid(event.get("app_user_id"))
    if user_id is None:
        raise HTTPException(status_code=503, detail="Nie znaleziono konta zakupu DOCX.")
    transaction_id = event.get("transaction_id")
    if not isinstance(transaction_id, str) or not transaction_id.strip():
        raise HTTPException(status_code=400, detail="Brak identyfikatora transakcji DOCX.")
    event_id = _required_event_id(event.get("id"))
    try:
        result = get_supabase_client().rpc(
            "record_revenuecat_docx_purchase",
            {
                "p_user_id": user_id,
                "p_environment": environment,
                "p_store": store,
                "p_transaction_id": transaction_id.strip(),
                "p_event_id": event_id,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(status_code=503, detail="Nie udało się zapisać zakupu DOCX.") from exc
    if not isinstance(result.data, str) or result.data not in {"applied", "duplicate"}:
        logger.error("RevenueCat DOCX purchase was rejected by the database.")
        raise HTTPException(status_code=503, detail="Nie udało się zapisać zakupu DOCX.")
    return result.data


def _revenuecat_product_base(product: Any) -> str:
    return product.lower().split(":", 1)[0] if isinstance(product, str) else ""


def _revenuecat_snapshot_datetime(value: Any) -> datetime:
    if not isinstance(value, str):
        raise ValueError("Invalid RevenueCat date")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise ValueError("RevenueCat date has no timezone")
    return parsed.astimezone(timezone.utc)


def _standard_from_revenuecat_snapshot(
    payload: Any, environment: Literal["PRODUCTION", "SANDBOX"]
) -> tuple[int, str, str | None]:
    if not isinstance(payload, dict):
        raise ValueError("Invalid RevenueCat response")
    snapshot_ms = payload.get("request_date_ms")
    subscriber = payload.get("subscriber")
    if (
        isinstance(snapshot_ms, bool)
        or not isinstance(snapshot_ms, int)
        or snapshot_ms <= 0
        or not isinstance(subscriber, dict)
        or not isinstance(subscriber.get("subscriptions"), dict)
    ):
        raise ValueError("Invalid RevenueCat customer snapshot")
    try:
        snapshot_at = datetime.fromtimestamp(snapshot_ms / 1000, tz=timezone.utc)
    except (ValueError, OverflowError, OSError) as exc:
        raise ValueError("Invalid RevenueCat snapshot date") from exc

    active: list[tuple[datetime, str]] = []
    for product, subscription in subscriber["subscriptions"].items():
        plan = REVENUECAT_STANDARD_PRODUCTS.get(_revenuecat_product_base(product))
        if plan is None:
            continue
        if (
            not isinstance(subscription, dict)
            or not isinstance(subscription.get("is_sandbox"), bool)
            or "refunded_at" not in subscription
        ):
            raise ValueError("Invalid RevenueCat subscription")
        if subscription["is_sandbox"] != (environment == "SANDBOX"):
            raise ValueError("Mixed RevenueCat environments")
        if subscription["refunded_at"] is not None:
            _revenuecat_snapshot_datetime(subscription["refunded_at"])
            continue
        expires = _revenuecat_snapshot_datetime(subscription.get("expires_date"))
        grace_end = subscription.get("grace_period_expires_date")
        if grace_end is not None:
            expires = max(expires, _revenuecat_snapshot_datetime(grace_end))
        if expires > snapshot_at:
            active.append((expires, plan))

    if not active:
        return snapshot_ms, "free", None
    expires, plan = max(active)
    return snapshot_ms, plan, expires.isoformat()


async def _sync_revenuecat_standard(user_id: str, event_timestamp_ms: int) -> None:
    secret = os.getenv("REVENUECAT_API_SECRET", "").strip()
    environment = os.getenv("REVENUECAT_STANDARD_ENVIRONMENT", "").strip().upper()
    if not secret or environment not in ("PRODUCTION", "SANDBOX"):
        raise HTTPException(
            status_code=503,
            detail="Synchronizacja RevenueCat nie jest skonfigurowana.",
        )
    try:
        async with httpx.AsyncClient(timeout=10.0) as client:
            response = await client.get(
                f"https://api.revenuecat.com/v1/subscribers/{user_id}",
                headers={"Authorization": f"Bearer {secret}"},
            )
            response.raise_for_status()
            payload = response.json()
        snapshot_ms, plan, expires = _standard_from_revenuecat_snapshot(
            payload, environment
        )
        if snapshot_ms < event_timestamp_ms:
            raise ValueError("RevenueCat snapshot precedes the event")
    except (httpx.HTTPError, ValueError) as exc:
        logger.error(
            "Could not retrieve or validate RevenueCat customer state (%s).",
            type(exc).__name__,
        )
        raise HTTPException(
            status_code=503,
            detail="Nie udało się zsynchronizować subskrypcji.",
        ) from exc

    try:
        result = get_supabase_client().rpc(
            "sync_revenuecat_standard",
            {
                "p_user_id": user_id,
                "p_snapshot_ms": snapshot_ms,
                "p_plan": plan,
                "p_expires_at": expires,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(status_code=503, detail="Nie udało się zapisać subskrypcji.") from exc
    if not isinstance(result.data, str) or result.data not in {
        "updated", "duplicate", "stale",
    }:
        logger.error("RevenueCat standard synchronization was rejected.")
        raise HTTPException(status_code=503, detail="Nie udało się zapisać subskrypcji.")


def _revenuecat_amount_pln(event: dict[str, Any]) -> float | None:
    amount = event.get("price_in_purchased_currency")
    currency = event.get("currency")
    if (
        currency != "PLN"
        or isinstance(amount, bool)
        or not isinstance(amount, (int, float))
        or not math.isfinite(amount)
        or amount < 0
    ):
        return None
    return float(amount)


def _revenuecat_analytics_fields(
    event: dict[str, Any],
    *,
    recurring: bool,
) -> dict[str, Any]:
    amount = event.get("price_in_purchased_currency")
    metadata = {
        "product_id": event.get("product_id")
        if isinstance(event.get("product_id"), str)
        else None,
        "currency": event.get("currency")
        if isinstance(event.get("currency"), str)
        else None,
        "price_in_purchased_currency": amount
        if isinstance(amount, (int, float))
        and not isinstance(amount, bool)
        and math.isfinite(amount)
        else None,
        "period_type": event.get("period_type")
        if isinstance(event.get("period_type"), str)
        else None,
    }
    return {
        "analytics_event_name": "purchase_completed",
        "analytics_revenue_pln": _revenuecat_amount_pln(event),
        "analytics_recurring": recurring,
        "analytics_metadata": metadata,
    }


def _stripe_amount_pln(amount_minor: Any, currency: Any) -> float | None:
    if (
        not isinstance(currency, str)
        or currency.lower() != "pln"
        or isinstance(amount_minor, bool)
        or not isinstance(amount_minor, int)
        or amount_minor < 0
    ):
        return None
    return amount_minor / 100


def _parse_revenuecat_expiration(expiration_ms: Any) -> datetime | None:
    if expiration_ms is None:
        return None
    try:
        return datetime.fromtimestamp(
            float(expiration_ms) / 1000.0,
            tz=timezone.utc,
        )
    except (TypeError, ValueError, OverflowError, OSError) as exc:
        raise HTTPException(
            status_code=400,
            detail="Nieprawidłowa data wygaśnięcia subskrypcji Enterprise.",
        ) from exc


def _is_currently_active(is_active: Any, expires_at: Any) -> bool:
    if not is_active:
        return False
    if expires_at is None:
        return True
    if not isinstance(expires_at, str):
        raise HTTPException(status_code=500, detail="Nieprawidłowa data wygaśnięcia planu.")
    try:
        expiration = datetime.fromisoformat(expires_at.replace("Z", "+00:00"))
    except ValueError as exc:
        raise HTTPException(
            status_code=500,
            detail="Nieprawidłowa data wygaśnięcia planu.",
        ) from exc
    if expiration.tzinfo is None:
        expiration = expiration.replace(tzinfo=timezone.utc)
    return expiration > datetime.now(timezone.utc)


@billing_router.get("/me/quota")
async def get_user_quota(authorization: str | None = Header(default=None)):
    """Return the authenticated user's current analysis quota."""
    user = await get_current_user(authorization)
    result = (
        get_supabase_client()
        .table("user_profiles")
        .select(
            "free_analyses_left,paid_credits,is_pro,pro_expires_at,"
            "is_lifetime,monthly_usage_count,usage_reset_at,account_type,"
            "is_enterprise,enterprise_expires_at,enterprise_trial_used"
        )
        .eq("id", user.id)
        .maybe_single()
        .execute()
    )
    if not result.data:
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu użytkownika.")
    return result.data


@billing_router.get("/admin/kpis")
async def get_investor_kpis(
    x_admin_key: str | None = Header(default=None, alias="x-admin-key"),
):
    """Return aggregate business metrics to an administrator."""
    if not ADMIN_STATS_SECRET:
        raise HTTPException(
            status_code=503,
            detail="Raport KPI nie jest skonfigurowany.",
        )
    if not x_admin_key or not hmac.compare_digest(
        x_admin_key.encode("utf-8"),
        ADMIN_STATS_SECRET.encode("utf-8"),
    ):
        raise HTTPException(status_code=401, detail="Brak dostępu do statystyk.")

    try:
        result = (
            get_supabase_client()
            .table("investor_kpi_dashboard")
            .select(
                "registered_users_total,active_users,analysis_count_total,"
                "active_users_30d,conversion_rate_percent,revenue_pln_total,"
                "mrr_pln,estimated_api_cost_pln,"
                "analyses_without_cost_count,purchases_without_pln_count"
            )
            .single()
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        logger.warning(
            "Could not load investor KPI dashboard (%s).",
            type(exc).__name__,
        )
        raise HTTPException(
            status_code=503,
            detail="Nie udało się pobrać raportu KPI.",
        ) from exc

    if not result.data:
        raise HTTPException(
            status_code=503,
            detail="Raport KPI nie zwrócił danych.",
        )
    return result.data


def _require_billing_admin_key(key: str | None) -> None:
    if not BILLING_RECONCILIATION_ADMIN_SECRET:
        raise HTTPException(status_code=503, detail="Przegląd rozliczeń nie jest skonfigurowany.")
    if not key or not hmac.compare_digest(
        key.encode("utf-8"), BILLING_RECONCILIATION_ADMIN_SECRET.encode("utf-8")
    ):
        raise HTTPException(status_code=401, detail="Brak dostępu do rozliczeń.")


@billing_router.get("/admin/reconciliation/docx-refunds")
async def list_pending_docx_refunds(
    response: Response,
    limit: int = Query(default=50, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    x_billing_admin_key: str | None = Header(default=None, alias="x-billing-admin-key"),
):
    """List unresolved DOCX cancellations and reversals for billing administrators."""
    response.headers["Cache-Control"] = "no-store"
    _require_billing_admin_key(x_billing_admin_key)

    try:
        result = (
            get_supabase_client()
            .table("revenuecat_reconciliation_queue")
            .select("event_id,event_type,created_at,details")
            .is_("resolved_at", "null")
            .in_("event_type", ["CANCELLATION", "REFUND_REVERSED"])
            .order("created_at")
            .order("event_id")
            .range(offset, offset + limit)
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not load DOCX refunds awaiting reconciliation.")
        raise HTTPException(
            status_code=503, detail="Nie udało się pobrać nierozliczonych zwrotów."
        ) from exc
    if not isinstance(result.data, list):
        raise HTTPException(
            status_code=503, detail="Nieprawidłowa odpowiedź listy zwrotów."
        )
    return {
        "items": result.data[:limit],
        "offset": offset,
        "limit": limit,
        "has_more": len(result.data) > limit,
    }


@billing_router.get("/admin/reconciliation/stripe-enterprise")
async def list_pending_stripe_enterprise(
    response: Response,
    limit: int = Query(default=50, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    x_billing_admin_key: str | None = Header(default=None, alias="x-billing-admin-key"),
):
    """List unresolved Stripe Enterprise events for billing administrators."""
    response.headers["Cache-Control"] = "no-store"
    _require_billing_admin_key(x_billing_admin_key)

    try:
        result = (
            get_supabase_client()
            .table("stripe_enterprise_reconciliation_queue")
            .select("event_id,event_type,created_at,details")
            .is_("resolved_at", "null")
            .order("created_at")
            .order("event_id")
            .range(offset, offset + limit)
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not load Stripe Enterprise events awaiting reconciliation.")
        raise HTTPException(
            status_code=503, detail="Nie udało się pobrać zdarzeń Stripe."
        ) from exc
    if not isinstance(result.data, list):
        raise HTTPException(
            status_code=503, detail="Nieprawidłowa odpowiedź listy zdarzeń Stripe."
        )
    return {
        "items": result.data[:limit],
        "offset": offset,
        "limit": limit,
        "has_more": len(result.data) > limit,
    }


@billing_router.get("/admin/reconciliation/stripe-docx-refunds")
async def list_pending_stripe_docx_refunds(
    response: Response,
    limit: int = Query(default=50, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    x_billing_admin_key: str | None = Header(default=None, alias="x-billing-admin-key"),
):
    """List unresolved Stripe refunds and DOCX purchase cases."""
    response.headers["Cache-Control"] = "no-store"
    _require_billing_admin_key(x_billing_admin_key)

    try:
        result = (
            get_supabase_client()
            .table("stripe_docx_reconciliation_queue")
            .select("event_id,event_type,created_at,details")
            .is_("resolved_at", "null")
            .order("created_at")
            .order("event_id")
            .range(offset, offset + limit)
            .execute()
        )
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not load Stripe DOCX refunds awaiting reconciliation.")
        raise HTTPException(
            status_code=503, detail="Nie udało się pobrać nierozliczonych zwrotów Stripe."
        ) from exc
    if not isinstance(result.data, list):
        raise HTTPException(
            status_code=503, detail="Nieprawidłowa odpowiedź listy zwrotów Stripe."
        )
    return {
        "items": result.data[:limit],
        "offset": offset,
        "limit": limit,
        "has_more": len(result.data) > limit,
    }


@billing_router.post(
    "/admin/reconciliation/stripe-docx-refunds/{event_id}/resolve"
)
async def resolve_stripe_docx_reconciliation_without_balance_change(
    event_id: str,
    payload: DocxReconciliationResolution,
    response: Response,
    x_billing_admin_key: str | None = Header(default=None, alias="x-billing-admin-key"),
):
    """Close a reviewed Stripe refund case without changing the credit balance."""
    response.headers["Cache-Control"] = "no-store"
    _require_billing_admin_key(x_billing_admin_key)

    operator = payload.operator.strip()
    note = payload.note.strip()
    if len(operator) < 2 or len(note) < 10:
        raise HTTPException(status_code=422, detail="Podaj operatora i uzasadnienie zamknięcia.")

    try:
        result = get_supabase_client().rpc(
            "resolve_stripe_docx_reconciliation_without_balance_change",
            {
                "p_event_id": event_id,
                "p_operator": operator,
                "p_note": note,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not manually resolve Stripe DOCX refund event.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zamknąć sprawy zwrotu Stripe."
        ) from exc

    if result.data == "resolved":
        return {"status": "resolved", "balance_changed": False}
    if result.data == "already_resolved":
        raise HTTPException(status_code=409, detail="Sprawa została już zamknięta.")
    if result.data == "not_found":
        raise HTTPException(status_code=404, detail="Nie znaleziono sprawy.")
    if result.data == "invalid":
        raise HTTPException(status_code=400, detail="Nieprawidłowe dane sprawy.")
    logger.error("Stripe DOCX reconciliation resolution was rejected: %s", result.data)
    raise HTTPException(status_code=503, detail="Nie udało się zamknąć sprawy.")


@billing_router.post("/admin/reconciliation/docx-refunds/{event_id}/resolve")
async def resolve_docx_reconciliation_without_balance_change(
    event_id: str,
    payload: DocxReconciliationResolution,
    response: Response,
    x_billing_admin_key: str | None = Header(default=None, alias="x-billing-admin-key"),
):
    """Close a reviewed DOCX case without changing the user's credit balance."""
    response.headers["Cache-Control"] = "no-store"
    _require_billing_admin_key(x_billing_admin_key)

    operator = payload.operator.strip()
    note = payload.note.strip()
    if len(operator) < 2 or len(note) < 10:
        raise HTTPException(status_code=422, detail="Podaj operatora i uzasadnienie zamknięcia.")

    try:
        result = get_supabase_client().rpc(
            "resolve_docx_reconciliation_without_balance_change",
            {
                "p_event_id": event_id,
                "p_operator": operator,
                "p_note": note,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not manually resolve DOCX reconciliation event.")
        raise HTTPException(
            status_code=503, detail="Nie udało się zamknąć sprawy rozliczeniowej."
        ) from exc

    if result.data == "resolved":
        return {"status": "resolved", "balance_changed": False}
    if result.data == "already_resolved":
        raise HTTPException(status_code=409, detail="Ta sprawa została już rozliczona.")
    if result.data == "not_found":
        raise HTTPException(status_code=404, detail="Nie znaleziono sprawy DOCX.")
    if result.data == "invalid":
        raise HTTPException(status_code=400, detail="Nieprawidłowa sprawa DOCX.")
    logger.error("Manual DOCX reconciliation was rejected by the database.")
    raise HTTPException(status_code=503, detail="Nie udało się zamknąć sprawy rozliczeniowej.")


@billing_router.delete("/me/account")
async def delete_user_account(authorization: str | None = Header(default=None)):
    """Permanently delete the authenticated user's Supabase Auth account."""
    user = await get_current_user(authorization)
    try:
        get_supabase_client().auth.admin.delete_user(user.id)
    except AuthRetryableError as exc:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się połączyć z usługą autoryzacji.",
        ) from exc
    except AuthError as exc:
        raise HTTPException(
            status_code=502,
            detail="Nie udało się usunąć konta.",
        ) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się połączyć z usługą autoryzacji.",
        ) from exc
    return {"status": "deleted"}


@billing_router.patch("/me/account-type")
async def update_account_type(
    payload: AccountTypeUpdate,
    authorization: str | None = Header(default=None),
):
    """Update the authenticated user's account type without resetting usage."""
    user = await get_current_user(authorization)
    client = get_supabase_client()
    result = (
        client.table("user_profiles")
        .update({"account_type": payload.account_type})
        .eq("id", user.id)
        .select("account_type")
        .maybe_single()
        .execute()
    )
    if not result.data:
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu użytkownika.")

    cap_column = (
        "lifetime_cap_business"
        if payload.account_type == "business"
        else "lifetime_cap_individual"
    )
    fallback_limit = 20 if payload.account_type == "business" else 10
    config_result = (
        client.table("app_promo_config")
        .select(cap_column)
        .eq("id", 1)
        .maybe_single()
        .execute()
    )
    monthly_limit = (
        config_result.data.get(cap_column)
        if config_result.data
        else None
    )

    return {
        "status": "ok",
        "account_type": payload.account_type,
        "monthly_limit": fallback_limit if monthly_limit is None else monthly_limit,
    }


@billing_router.post("/me/enterprise-trial")
async def start_enterprise_trial(
    authorization: str | None = Header(default=None),
):
    """Start the authenticated business user's one-time Enterprise trial."""
    user = await get_current_user(authorization)
    result = (
        get_supabase_client()
        .rpc("start_enterprise_trial", {"p_user_id": user.id})
        .execute()
    )
    if not isinstance(result.data, dict):
        raise HTTPException(
            status_code=500,
            detail="Nieprawidłowa odpowiedź przy uruchamianiu triala Enterprise.",
        )

    status = result.data.get("status")
    if status == "started":
        return result.data
    if status == "business_required":
        raise HTTPException(
            status_code=403,
            detail="Trial Enterprise jest dostępny tylko dla kont firmowych.",
        )
    if status == "active_plan":
        raise HTTPException(
            status_code=409,
            detail="Trialu nie można rozpocząć przy aktywnym płatnym planie.",
        )
    if status == "already_used":
        raise HTTPException(status_code=409, detail="Trial Enterprise został już wykorzystany.")
    if status == "profile_not_found":
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu użytkownika.")
    if status == "forbidden":
        raise HTTPException(status_code=403, detail="Brak uprawnień do uruchomienia triala.")
    raise HTTPException(
        status_code=500,
        detail="Nieznany status uruchomienia triala Enterprise.",
    )


@billing_router.get("/promo-status")
async def get_promo_status(authorization: str | None = Header(default=None)):
    """Return the current promotion settings for the authenticated app user."""
    user = await get_current_user(authorization)
    profile_result = (
        get_supabase_client()
        .table("user_profiles")
        .select(
            "account_type,enterprise_trial_used,is_enterprise,enterprise_expires_at,"
            "is_pro,pro_expires_at,is_lifetime"
        )
        .eq("id", user.id)
        .maybe_single()
        .execute()
    )
    if not profile_result.data:
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu użytkownika.")

    account_type = profile_result.data.get("account_type", "individual")
    if account_type not in {"individual", "business"}:
        raise HTTPException(status_code=500, detail="Nieprawidłowy typ konta użytkownika.")
    enterprise_trial_available = (
        account_type == "business"
        and not profile_result.data.get("enterprise_trial_used", False)
        and not profile_result.data.get("is_lifetime", False)
        and not _is_currently_active(
            profile_result.data.get("is_pro"),
            profile_result.data.get("pro_expires_at"),
        )
        and not _is_currently_active(
            profile_result.data.get("is_enterprise"),
            profile_result.data.get("enterprise_expires_at"),
        )
    )
    cap_column = (
        "lifetime_cap_business"
        if account_type == "business"
        else "lifetime_cap_individual"
    )
    fallback_cap = 20 if account_type == "business" else 10

    result = (
        get_supabase_client()
        .table("app_promo_config")
        .select(
            "promo_active,promo_name,promo_ends_at,"
            "single_letter_price_pln,lifetime_price_pln,"
            "lifetime_cap_individual,lifetime_cap_business,"
            "enterprise_monthly_price_pln,enterprise_trial_days"
        )
        .eq("id", 1)
        .maybe_single()
        .execute()
    )
    if not result.data:
        return {
            "promo_active": False,
            "standard_promo_active": standard_promotion_active(),
            "standard_promo_starts_at": STANDARD_PROMO_START.isoformat(),
            "standard_promo_ends_at": STANDARD_PROMO_END.isoformat(),
            "account_type": account_type,
            "lifetime_monthly_cap": fallback_cap,
            "enterprise_trial_days": 7,
            "enterprise_trial_available": enterprise_trial_available,
        }

    return {
        **result.data,
        "standard_promo_active": standard_promotion_active(),
        "standard_promo_starts_at": STANDARD_PROMO_START.isoformat(),
        "standard_promo_ends_at": STANDARD_PROMO_END.isoformat(),
        "account_type": account_type,
        "lifetime_monthly_cap": result.data.get(cap_column, fallback_cap),
        "enterprise_trial_days": result.data.get("enterprise_trial_days", 7),
        "enterprise_trial_available": enterprise_trial_available,
    }


@billing_router.post("/billing/create-enterprise-checkout")
async def create_enterprise_stripe_checkout(
    authorization: str | None = Header(default=None),
):
    """Create a Stripe subscription checkout for an eligible business user."""
    user = await get_current_user(authorization)
    if os.getenv("STRIPE_ENTERPRISE_CHECKOUT_ENABLED", "").lower() != "true":
        raise HTTPException(
            status_code=503,
            detail="Nowe zakupy Stripe Enterprise są tymczasowo wyłączone.",
        )
    if not os.getenv("STRIPE_SECRET_KEY") or not STRIPE_ENTERPRISE_PRICE_ID:
        raise HTTPException(
            status_code=503,
            detail="Płatności Enterprise w Stripe nie są skonfigurowane.",
        )

    client = get_supabase_client()
    profile_result = (
        client.table("user_profiles")
        .select(
            "email,account_type,enterprise_trial_used,is_enterprise,"
            "enterprise_expires_at,is_pro,pro_expires_at,is_lifetime"
        )
        .eq("id", user.id)
        .maybe_single()
        .execute()
    )
    profile = profile_result.data
    if not profile:
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu użytkownika.")
    if profile.get("account_type") != "business":
        raise HTTPException(
            status_code=403,
            detail="Subskrypcja Enterprise jest dostępna tylko dla kont firmowych.",
        )
    if _is_currently_active(
        profile.get("is_enterprise"),
        profile.get("enterprise_expires_at"),
    ):
        raise HTTPException(
            status_code=409,
            detail="Konto ma już aktywną subskrypcję Enterprise.",
        )

    customer_email = user.email or profile.get("email")
    if not customer_email:
        raise HTTPException(
            status_code=400,
            detail="Konto musi mieć przypisany adres e-mail do płatności.",
        )

    has_active_paid_plan = profile.get("is_lifetime", False) or _is_currently_active(
        profile.get("is_pro"),
        profile.get("pro_expires_at"),
    )
    trial_applied = (
        not profile.get("enterprise_trial_used", False)
        and not has_active_paid_plan
    )

    trial_days = 7
    if trial_applied:
        trial_config = (
            client.table("app_promo_config")
            .select("enterprise_trial_days")
            .eq("id", 1)
            .maybe_single()
            .execute()
        )
        configured_trial_days = (
            trial_config.data.get("enterprise_trial_days")
            if trial_config.data
            else None
        )
        if configured_trial_days is not None:
            trial_days = configured_trial_days
        if not isinstance(trial_days, int) or trial_days <= 0:
            raise HTTPException(
                status_code=500,
                detail="Nieprawidłowa konfiguracja okresu próbnego Enterprise.",
            )

    subscription_metadata = {
        "user_id": user.id,
        "plan_type": "enterprise",
        "trial_applied": str(trial_applied).lower(),
    }
    subscription_data: dict[str, Any] = {"metadata": subscription_metadata}
    if trial_applied:
        subscription_data["trial_period_days"] = trial_days

    try:
        session = stripe.checkout.Session.create(
            mode="subscription",
            payment_method_types=["card"],
            customer_email=customer_email,
            client_reference_id=user.id,
            line_items=[{"price": STRIPE_ENTERPRISE_PRICE_ID, "quantity": 1}],
            subscription_data=subscription_data,
            tax_id_collection={"enabled": True},
            metadata={
                "plan_type": "enterprise",
                "trial_applied": str(trial_applied).lower(),
                "user_id": user.id,
            },
            success_url="https://klero.app/sukces-enterprise",
            cancel_url="https://klero.app/anulowano",
        )
    except stripe.error.StripeError as exc:
        raise HTTPException(
            status_code=502,
            detail="Nie udało się utworzyć sesji płatności Enterprise.",
        ) from exc

    if not session.url:
        raise HTTPException(
            status_code=502,
            detail="Stripe nie zwrócił adresu sesji płatności.",
        )
    return {"checkout_url": session.url, "trial_applied": trial_applied}


WEB_APP_URL = os.getenv("WEB_APP_URL", "https://app.smartbeautymedia.com").rstrip("/")

# plan_code -> (cena w groszach, interval_count w miesiącach, tylko w promocji)
WEB_STANDARD_PLANS = {
    "std_1m": (2500, 1, False),
    "std_3m": (6499, 3, True),
    "std_6m": (10499, 6, True),
    "std_12m": (14999, 12, True),
}
WEB_DOCX_PRICE_GROSZE = 200
WEB_PLAN_LABELS = {
    "std_1m": "Klero Standard — 1 miesiąc",
    "std_3m": "Klero Standard — 3 miesiące",
    "std_6m": "Klero Standard — 6 miesięcy",
    "std_12m": "Klero Standard — 12 miesięcy",
}
WEB_STANDARD_BASE_PRICE_GROSZE = 2500


def _set_standard_renewal_to_base_price(
    subscription: dict[str, Any], plan: str
) -> None:
    plan_details = WEB_STANDARD_PLANS.get(plan)
    if plan_details is None:
        raise HTTPException(status_code=503, detail="Nieprawidłowy plan Standard.")
    _, months, promo_only = plan_details
    if not promo_only:
        return

    items = (subscription.get("items") or {}).get("data")
    if not isinstance(items, list) or len(items) != 1:
        raise HTTPException(
            status_code=503,
            detail="Nie udało się ustalić ceny odnowienia subskrypcji.",
        )
    item = items[0]
    price = item.get("price") or item.get("plan") or {}
    recurring = price.get("recurring") or {}
    base_amount = WEB_STANDARD_BASE_PRICE_GROSZE * months
    if (
        price.get("currency") == "pln"
        and price.get("unit_amount") == base_amount
        and recurring.get("interval") == "month"
        and recurring.get("interval_count") == months
    ):
        return

    product = price.get("product")
    product_id = product.get("id") if isinstance(product, dict) else product
    item_id = item.get("id")
    subscription_id = subscription.get("id")
    quantity = item.get("quantity", 1)
    if (
        not isinstance(product_id, str)
        or not product_id
        or not isinstance(item_id, str)
        or not item_id
        or not isinstance(subscription_id, str)
        or not subscription_id
        or isinstance(quantity, bool)
        or not isinstance(quantity, int)
        or quantity < 1
    ):
        raise HTTPException(
            status_code=503,
            detail="Nie udało się ustalić ceny odnowienia subskrypcji.",
        )

    try:
        base_price = stripe.Price.create(
            product=product_id,
            currency="pln",
            unit_amount=base_amount,
            recurring={"interval": "month", "interval_count": months},
            idempotency_key=f"klero-standard-base-{subscription_id}-{plan}",
        )
        base_price_id = (
            base_price.get("id") if isinstance(base_price, dict) else base_price.id
        )
        if not isinstance(base_price_id, str) or not base_price_id:
            raise HTTPException(
                status_code=503,
                detail="Stripe nie zwrócił ceny odnowienia subskrypcji.",
            )
        stripe.Subscription.modify(
            subscription_id,
            items=[{"id": item_id, "price": base_price_id, "quantity": quantity}],
            proration_behavior="none",
            idempotency_key=f"klero-standard-base-{subscription_id}-{plan}-update",
        )
    except stripe.error.StripeError as exc:
        logger.error(
            "Stripe Standard renewal price update failed: %s", type(exc).__name__
        )
        raise HTTPException(
            status_code=503,
            detail="Nie udało się ustawić ceny odnowienia subskrypcji.",
        ) from exc


class WebCheckoutRequest(BaseModel):
    product: Literal["std_1m", "std_3m", "std_6m", "std_12m", "docx_single"]


@billing_router.post("/billing/create-web-checkout")
async def create_web_checkout(
    body: WebCheckoutRequest,
    authorization: str | None = Header(default=None),
):
    """Create a Stripe Checkout session for web purchases (Standard or one DOCX)."""
    user = await get_current_user(authorization)
    if (
        body.product == "docx_single"
        and os.getenv("STRIPE_DOCX_PURCHASE_ENABLED", "").lower() != "true"
    ):
        raise HTTPException(status_code=503, detail="Zakup DOCX jest wyłączony.")
    if not os.getenv("STRIPE_SECRET_KEY"):
        raise HTTPException(status_code=503, detail="Płatności Stripe nie są skonfigurowane.")

    client = get_supabase_client()
    profile = (
        client.table("user_profiles")
        .select("email,stripe_customer_id,subscription_plan_code,subscription_expires_at")
        .eq("id", user.id)
        .maybe_single()
        .execute()
        .data
    )
    if not profile:
        raise HTTPException(status_code=404, detail="Nie znaleziono profilu użytkownika.")

    customer_kwargs: dict[str, Any] = {}
    if profile.get("stripe_customer_id"):
        customer_kwargs["customer"] = profile["stripe_customer_id"]
    else:
        email = user.email or profile.get("email")
        if not email:
            raise HTTPException(
                status_code=400,
                detail="Konto musi mieć przypisany adres e-mail do płatności.",
            )
        customer_kwargs["customer_email"] = email

    common: dict[str, Any] = {
        "client_reference_id": user.id,
        "success_url": f"{WEB_APP_URL}/?payment=success",
        "cancel_url": f"{WEB_APP_URL}/?payment=cancel",
        **customer_kwargs,
    }

    if body.product == "docx_single":
        params = {
            **common,
            "mode": "payment",
            "line_items": [
                {
                    "price_data": {
                        "currency": "pln",
                        "unit_amount": WEB_DOCX_PRICE_GROSZE,
                        "product_data": {"name": "Klero — jedno pobranie DOCX"},
                    },
                    "quantity": 1,
                }
            ],
            "metadata": {"plan_type": "docx", "user_id": user.id},
            "payment_intent_data": {
                "metadata": {"plan_type": "docx", "user_id": user.id}
            },
        }
    else:
        price, months, promo_only = WEB_STANDARD_PLANS[body.product]
        if promo_only and not standard_promotion_active():
            raise HTTPException(status_code=409, detail="Promocja nie jest już dostępna.")
        current = profile.get("subscription_plan_code") or "free"
        if current != "free" and _is_currently_active(
            True, profile.get("subscription_expires_at")
        ):
            raise HTTPException(
                status_code=409, detail="Konto ma już aktywną subskrypcję Standard."
            )
        metadata = {"plan_type": "standard", "plan_code": body.product, "user_id": user.id}
        params = {
            **common,
            "mode": "subscription",
            "line_items": [
                {
                    "price_data": {
                        "currency": "pln",
                        "unit_amount": price,
                        "recurring": {"interval": "month", "interval_count": months},
                        "product_data": {"name": WEB_PLAN_LABELS[body.product]},
                    },
                    "quantity": 1,
                }
            ],
            "subscription_data": {"metadata": metadata},
            "metadata": metadata,
        }

    try:
        session = stripe.checkout.Session.create(**params)
    except stripe.error.StripeError as exc:
        logger.error("Stripe web checkout creation failed: %s", type(exc).__name__)
        raise HTTPException(
            status_code=502, detail="Nie udało się utworzyć sesji płatności."
        ) from exc
    if not session.url:
        raise HTTPException(status_code=502, detail="Stripe nie zwrócił adresu płatności.")
    return {"checkout_url": session.url}


@billing_router.post("/billing/create-portal-session")
async def create_portal_session(authorization: str | None = Header(default=None)):
    """Open the Stripe customer portal to manage or cancel a web subscription."""
    user = await get_current_user(authorization)
    if not os.getenv("STRIPE_SECRET_KEY"):
        raise HTTPException(status_code=503, detail="Płatności Stripe nie są skonfigurowane.")
    profile = (
        get_supabase_client()
        .table("user_profiles")
        .select("stripe_customer_id")
        .eq("id", user.id)
        .maybe_single()
        .execute()
        .data
    )
    customer_id = (profile or {}).get("stripe_customer_id")
    if not customer_id:
        raise HTTPException(
            status_code=404, detail="Brak subskrypcji opłaconej przez Stripe."
        )
    try:
        session = stripe.billing_portal.Session.create(
            customer=customer_id, return_url=f"{WEB_APP_URL}/"
        )
    except stripe.error.StripeError as exc:
        logger.error("Stripe portal creation failed: %s", type(exc).__name__)
        raise HTTPException(
            status_code=502, detail="Nie udało się otworzyć panelu subskrypcji."
        ) from exc
    return {"portal_url": session.url}


def _sync_stripe_standard_subscription(event: dict[str, Any]) -> bool:
    event_type = event.get("type")
    item = event.get("data", {}).get("object", {})
    if (item.get("metadata") or {}).get("plan_type") != "standard":
        return False

    subscription_id = (
        item.get("subscription")
        if event_type == "checkout.session.completed"
        else item.get("id")
    )
    if not isinstance(subscription_id, str) or not subscription_id:
        raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")
    try:
        retrieved = stripe.Subscription.retrieve(subscription_id)
    except stripe.error.StripeError as exc:
        raise HTTPException(
            status_code=503, detail="Nie udało się pobrać stanu subskrypcji Stripe."
        ) from exc
    subscription = (
        retrieved.to_dict_recursive()
        if hasattr(retrieved, "to_dict_recursive")
        else dict(retrieved)
    )
    metadata = subscription.get("metadata") or {}
    user_id = _required_user_uuid(metadata.get("user_id"))
    plan = metadata.get("plan_code")
    if not user_id or plan not in WEB_STANDARD_PLANS:
        raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")

    status = subscription.get("status")
    if status in {"past_due", "unpaid", "incomplete"}:
        return True
    if status in {"active", "trialing"}:
        _set_standard_renewal_to_base_price(subscription, plan)
    period_end = _stripe_subscription_period_end(subscription)
    now_ts = datetime.now(timezone.utc).timestamp()
    if status in {"active", "trialing", "canceled"} and period_end is None:
        raise HTTPException(status_code=503, detail="Zdarzenie Stripe wymaga wyjaśnienia.")
    if status in {"active", "trialing"} or (
        status == "canceled" and period_end is not None and period_end > now_ts
    ):
        new_plan = plan
        expires = datetime.fromtimestamp(period_end, tz=timezone.utc).isoformat()
    else:
        new_plan, expires = "free", None

    customer = subscription.get("customer")
    try:
        result = get_supabase_client().rpc(
            "sync_stripe_standard",
            {
                "p_user_id": user_id,
                "p_plan": new_plan,
                "p_expires_at": expires,
                "p_customer_id": customer if isinstance(customer, str) else None,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(status_code=503, detail="Nie udało się zapisać subskrypcji.") from exc
    if result.data != "updated":
        logger.error("Stripe Standard synchronization was rejected: %s", result.data)
        raise HTTPException(status_code=503, detail="Nie udało się zapisać subskrypcji.")
    if event_type == "checkout.session.completed":
        log_business_event(
            event_name="purchase_completed",
            user_id=user_id,
            revenue_pln=_stripe_amount_pln(item.get("amount_total"), item.get("currency")),
            meta={"provider": "stripe", "product_type": plan},
            source_key=f"stripe:{_required_event_id(event.get('id'))}",
            is_recurring=False,
        )
    return True


def _record_stripe_docx_purchase(event: dict[str, Any]) -> bool:
    session = event.get("data", {}).get("object", {})
    if (session.get("metadata") or {}).get("plan_type") != "docx":
        return False
    if session.get("payment_status") != "paid":
        return True
    user_id = _required_user_uuid(session.get("client_reference_id"))
    session_id = session.get("id")
    payment_intent = session.get("payment_intent")
    payment_intent_id = (
        payment_intent.get("id")
        if hasattr(payment_intent, "get")
        else payment_intent
    )
    amount_total = session.get("amount_total")
    currency = session.get("currency")
    if (
        not user_id
        or not isinstance(session_id, str)
        or not isinstance(payment_intent_id, str)
        or not payment_intent_id
        or isinstance(amount_total, bool)
        or not isinstance(amount_total, int)
        or amount_total != WEB_DOCX_PRICE_GROSZE
        or currency != "pln"
    ):
        _queue_stripe_docx_reconciliation(
            _required_event_id(event.get("id")),
            event.get("type", ""),
            {
                "reason": "missing_or_invalid_purchase_fields",
                "session_id": session_id if isinstance(session_id, str) else None,
                "user_id": user_id,
                "payment_intent_id": (
                    payment_intent_id if isinstance(payment_intent_id, str) else None
                ),
                "amount_total": amount_total if isinstance(amount_total, int) else None,
                "currency": currency if isinstance(currency, str) else None,
            },
        )
        logger.warning("Stripe DOCX purchase requires manual reconciliation.")
        return True
    try:
        result = get_supabase_client().rpc(
            "record_stripe_docx_purchase",
            {
                "p_user_id": user_id,
                "p_session_id": session_id,
                "p_payment_intent_id": payment_intent_id,
                "p_amount_total": amount_total,
                "p_currency": currency,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        raise HTTPException(status_code=503, detail="Nie udało się zapisać zakupu DOCX.") from exc
    if not isinstance(result.data, str) or result.data not in {
        "applied", "duplicate", "refunded", "pending_reconciliation"
    }:
        logger.error("Stripe DOCX purchase was rejected: %s", result.data)
        raise HTTPException(status_code=503, detail="Nie udało się zapisać zakupu DOCX.")
    if result.data == "pending_reconciliation":
        logger.warning("Stripe DOCX purchase requires manual reconciliation.")
    if result.data == "applied":
        log_business_event(
            event_name="purchase_completed",
            user_id=user_id,
            revenue_pln=_stripe_amount_pln(session.get("amount_total"), session.get("currency")),
            meta={"provider": "stripe", "product_type": "docx_single"},
            source_key=f"stripe:{_required_event_id(event.get('id'))}",
            is_recurring=False,
        )
    return True


def _reconcile_stripe_docx_refund(event: dict[str, Any]) -> bool:
    event_type = event.get("type")
    refund = event.get("data", {}).get("object", {})
    if not hasattr(refund, "get"):
        raise HTTPException(status_code=400, detail="Nieprawidłowe zdarzenie zwrotu Stripe.")

    payment_intent = refund.get("payment_intent")
    payment_intent_id = (
        payment_intent.get("id")
        if hasattr(payment_intent, "get")
        else payment_intent
    )
    charge = refund.get("charge")
    charge_id = charge.get("id") if hasattr(charge, "get") else charge
    amount = refund.get("amount")
    currency = refund.get("currency")
    status = refund.get("status")
    event_id = _required_event_id(event.get("id"))
    event_created = event.get("created")
    if isinstance(event_created, bool) or not isinstance(event_created, int):
        event_created = None

    details = {
        "refund_id": refund.get("id") if isinstance(refund.get("id"), str) else None,
        "payment_intent_id": (
            payment_intent_id if isinstance(payment_intent_id, str) else None
        ),
        "charge_id": charge_id if isinstance(charge_id, str) else None,
        "amount": amount if isinstance(amount, int) and not isinstance(amount, bool) else None,
        "currency": currency if isinstance(currency, str) else None,
        "status": status if isinstance(status, str) else None,
        "event_created": event_created,
        "livemode": event.get("livemode") if isinstance(event.get("livemode"), bool) else None,
    }

    try:
        result = get_supabase_client().rpc(
            "reconcile_stripe_docx_refund",
            {
                "p_event_id": event_id,
                "p_event_type": event_type,
                "p_refund_id": details["refund_id"],
                "p_payment_intent_id": details["payment_intent_id"],
                "p_charge_id": details["charge_id"],
                "p_amount": details["amount"],
                "p_currency": details["currency"],
                "p_status": details["status"],
                "p_event_created": details["event_created"],
                "p_details": details,
            },
        ).execute()
    except (APIError, httpx.HTTPError) as exc:
        logger.error("Could not reconcile Stripe refund event.")
        raise HTTPException(
            status_code=503, detail="Nie udało się rozliczyć zwrotu Stripe."
        ) from exc
    if not isinstance(result.data, str) or result.data not in {
        "applied", "restored", "duplicate", "pending", "manual", "resolved"
    }:
        logger.error("Stripe refund reconciliation was rejected: %s", result.data)
        raise HTTPException(
            status_code=503, detail="Nie udało się rozliczyć zwrotu Stripe."
        )
    if result.data == "manual":
        logger.warning("Stripe refund requires manual reconciliation.")
    return True


@billing_router.post("/webhooks/revenuecat")
async def revenuecat_webhook(
    request: Request,
    authorization: str | None = Header(default=None),
):
    """Process RevenueCat purchases and subscriptions exactly once per event."""
    if not REVENUECAT_SECRET:
        raise HTTPException(
            status_code=503,
            detail="Webhook RevenueCat nie jest skonfigurowany.",
        )
    expected_authorization = f"Bearer {REVENUECAT_SECRET}"
    if not authorization or not hmac.compare_digest(
        authorization.encode("utf-8"), expected_authorization.encode("utf-8")
    ):
        raise HTTPException(status_code=401, detail="Nieautoryzowany webhook RevenueCat.")

    try:
        payload = await request.json()
    except ValueError as exc:
        raise HTTPException(
            status_code=400,
            detail="Nieprawidłowy JSON webhooka RevenueCat.",
        ) from exc
    event = payload.get("event") if isinstance(payload, dict) else None
    if not isinstance(event, dict):
        raise HTTPException(status_code=400, detail="Nieprawidłowe zdarzenie RevenueCat.")

    product_id = event.get("product_id", "")
    product_id_lower = product_id.lower() if isinstance(product_id, str) else ""
    product_base = _revenuecat_product_base(product_id)
    new_product_base = _revenuecat_product_base(event.get("new_product_id"))
    sync_enabled = os.getenv("REVENUECAT_STANDARD_SYNC_ENABLED", "").lower() == "true"
    if event.get("type") == "TRANSFER" or (
        product_base == "klero_docx_single_2pln"
        and event.get("type") in ("CANCELLATION", "REFUND_REVERSED")
    ):
        if _queue_revenuecat_reconciliation(event):
            return {"status": "ok"}
        if (
            product_base == "klero_docx_single_2pln"
            and _reconcile_revenuecat_docx_refund(event)
        ):
            return {"status": "ok"}
        logger.error("RevenueCat event needs manual reconciliation.")
        raise HTTPException(status_code=503, detail="Zdarzenie wymaga uzgodnienia rozliczenia.")
    if product_base == "klero_docx_single_2pln":
        _record_revenuecat_docx_purchase(event)
        return {"status": "ok"}
    if (
        product_base in REVENUECAT_STANDARD_PRODUCTS
        or new_product_base in REVENUECAT_STANDARD_PRODUCTS
    ):
        if not sync_enabled:
            raise HTTPException(status_code=503, detail="Synchronizacja Standard jest wyłączona.")
        _required_event_id(event.get("id"))
        expected_environment = os.getenv("REVENUECAT_STANDARD_ENVIRONMENT", "").strip().upper()
        if expected_environment not in {"PRODUCTION", "SANDBOX"}:
            raise HTTPException(status_code=503, detail="Brak konfiguracji środowiska RevenueCat.")
        if event.get("environment") not in ("PRODUCTION", "SANDBOX"):
            raise HTTPException(status_code=400, detail="Nieprawidłowe środowisko RevenueCat.")
        if event["environment"] != expected_environment:
            logger.warning("Ignoring RevenueCat event from a different environment.")
            return {"status": "ignored"}
        timestamp = event.get("event_timestamp_ms")
        if (
            isinstance(timestamp, bool)
            or not isinstance(timestamp, int)
            or timestamp <= 0
        ):
            raise HTTPException(status_code=400, detail="Nieprawidłowy czas zdarzenia RevenueCat.")
        user_id = _required_user_uuid(event.get("app_user_id"))
        if user_id is None:
            raise HTTPException(status_code=503, detail="Nie znaleziono konta RevenueCat.")
        await _sync_revenuecat_standard(user_id, timestamp)
        return {"status": "ok"}

    app_user_id = _required_user_uuid(event.get("app_user_id"))
    if app_user_id is None:
        return {"status": "ignored"}

    event_id = _required_event_id(event.get("id"))
    event_type = event.get("type")
    if event_type in {"NON_RENEWING_PURCHASE", "INITIAL_PURCHASE"} and (
        "lifetime" in product_id_lower
    ):
        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            is_pro=True,
            is_lifetime=True,
            **_revenuecat_analytics_fields(event, recurring=False),
        )
    elif event_type in {"NON_RENEWING_PURCHASE", "INITIAL_PURCHASE"} and (
        "single" in product_id_lower
    ):
        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            paid_credits=1,
            **_revenuecat_analytics_fields(event, recurring=False),
        )
    elif event_type in {"INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION"} and (
        "enterprise" in product_id_lower
    ):
        period_type = event.get("period_type")
        is_trial = isinstance(period_type, str) and period_type.upper() == "TRIAL"
        enterprise_expires_at = _parse_revenuecat_expiration(
            event.get("expiration_at_ms")
        )
        if enterprise_expires_at is None:
            raise HTTPException(
                status_code=400,
                detail="Brak daty wygaśnięcia subskrypcji Enterprise.",
            )

        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            is_enterprise=enterprise_expires_at > datetime.now(timezone.utc),
            enterprise_expires_at=enterprise_expires_at.isoformat(),
            enterprise_trial_used=True if is_trial else None,
            **_revenuecat_analytics_fields(event, recurring=True),
        )
    elif event_type in {"INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION"}:
        if "pro" in product_id_lower:
            expiration_ms = event.get("expiration_at_ms")
            expires_at = None
            if expiration_ms is not None:
                try:
                    expires_at = datetime.fromtimestamp(
                        float(expiration_ms) / 1000.0,
                        tz=timezone.utc,
                    ).isoformat()
                except (TypeError, ValueError, OverflowError, OSError) as exc:
                    raise HTTPException(
                        status_code=400,
                        detail="Nieprawidłowy czas wygaśnięcia subskrypcji.",
                    ) from exc

            _apply_billing_event(
                provider="revenuecat",
                event_id=event_id,
                user_id=app_user_id,
                is_pro=True,
                pro_expires_at=expires_at,
                **_revenuecat_analytics_fields(
                    event,
                    recurring=True,
                ),
            )
    elif event_type == "NON_RENEWING_PURCHASE" and "pack5" in product_id_lower:
        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            paid_credits=5,
            **_revenuecat_analytics_fields(event, recurring=False),
        )
    elif event_type == "EXPIRATION":
        if "enterprise" in product_id_lower:
            enterprise_expires_at = _parse_revenuecat_expiration(
                event.get("expiration_at_ms")
            )

            _apply_billing_event(
                provider="revenuecat",
                event_id=event_id,
                user_id=app_user_id,
                is_enterprise=False,
                enterprise_expires_at=(
                    enterprise_expires_at.isoformat()
                    if enterprise_expires_at is not None
                    else None
                ),
            )
        else:
            _apply_billing_event(
                provider="revenuecat",
                event_id=event_id,
                user_id=app_user_id,
                is_pro=False,
            )

    return {"status": "ok"}


@billing_router.post("/webhooks/stripe")
async def stripe_webhook(
    request: Request,
    stripe_signature: str | None = Header(default=None, alias="stripe-signature"),
):
    """Process signed Stripe checkout events exactly once per event."""
    if not STRIPE_WEBHOOK_SECRET:
        raise HTTPException(
            status_code=503,
            detail="Webhook Stripe nie jest skonfigurowany.",
        )
    if not stripe_signature:
        raise HTTPException(status_code=400, detail="Brak podpisu webhooka Stripe.")

    payload = await request.body()
    try:
        event = stripe.Webhook.construct_event(
            payload,
            stripe_signature,
            STRIPE_WEBHOOK_SECRET,
        )
    except (ValueError, stripe.error.SignatureVerificationError) as exc:
        raise HTTPException(
            status_code=400,
            detail="Nieprawidłowy podpis webhooka Stripe.",
        ) from exc

    if event.get("type") in STRIPE_DOCX_REFUND_EVENTS:
        if os.getenv("STRIPE_DOCX_REFUNDS_ENABLED", "").lower() != "true":
            raise HTTPException(
                status_code=503,
                detail="Obsługa zwrotów DOCX w Stripe jest wyłączona.",
            )
        _reconcile_stripe_docx_refund(event)
        return {"status": "ok"}

    if event["type"] in {
        "checkout.session.completed",
        "customer.subscription.created",
        "customer.subscription.updated",
        "customer.subscription.deleted",
    } and (
        _sync_stripe_enterprise_subscription(event)
        or _sync_stripe_standard_subscription(event)
    ):
        return {"status": "ok"}

    if event["type"] in {
        "checkout.session.completed",
        "checkout.session.async_payment_succeeded",
    } and _record_stripe_docx_purchase(event):
        return {"status": "ok"}

    if event["type"] == "checkout.session.completed":
        session = event["data"]["object"]
        metadata = session.get("metadata") or {}
        plan_type = metadata.get("plan_type", "single")
        user_id = _required_user_uuid(session.get("client_reference_id"))
        if user_id:
            stripe_event_id = _required_event_id(event.get("id"))

            if plan_type == "lifetime":
                _apply_billing_event(
                    provider="stripe",
                    event_id=stripe_event_id,
                    user_id=user_id,
                    is_pro=True,
                    is_lifetime=True,
                    analytics_event_name="purchase_completed",
                    analytics_revenue_pln=_stripe_amount_pln(
                        session.get("amount_total"),
                        session.get("currency"),
                    ),
                    analytics_metadata={
                        "product_type": "lifetime",
                        "currency": session.get("currency"),
                    },
                )
            elif plan_type == "single":
                _apply_billing_event(
                    provider="stripe",
                    event_id=stripe_event_id,
                    user_id=user_id,
                    paid_credits=1,
                    analytics_event_name="purchase_completed",
                    analytics_revenue_pln=_stripe_amount_pln(
                        session.get("amount_total"),
                        session.get("currency"),
                    ),
                    analytics_metadata={
                        "product_type": "single",
                        "currency": session.get("currency"),
                    },
                )
    elif event["type"] == "invoice.paid":
        invoice = event["data"]["object"]
        parent = invoice.get("parent") or {}
        subscription_details = parent.get("subscription_details") or {}
        metadata = (
            subscription_details.get("metadata")
            or invoice.get("metadata")
            or {}
        )
        if metadata.get("plan_type") == "enterprise":
            user_id = _required_user_uuid(metadata.get("user_id"))
            if user_id:
                log_business_event(
                    event_name="purchase_completed",
                    user_id=user_id,
                    revenue_pln=_stripe_amount_pln(
                        invoice.get("amount_paid"),
                        invoice.get("currency"),
                    ),
                    meta={
                        "provider": "stripe",
                        "product_type": "enterprise",
                        "currency": invoice.get("currency"),
                        "billing_reason": invoice.get("billing_reason"),
                    },
                    source_key=f"stripe:{_required_event_id(event.get('id'))}",
                    is_recurring=True,
                )
    return {"status": "ok"}
