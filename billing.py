import hmac
import os
from datetime import datetime, timezone
from typing import Any, Literal
from uuid import UUID

import httpx
import stripe
from fastapi import APIRouter, Header, HTTPException, Request
from dotenv import load_dotenv
from supabase_auth.errors import AuthApiError
from pydantic import BaseModel
from supabase import Client, create_client

load_dotenv(dotenv_path=os.path.join(os.path.dirname(__file__), ".env"))

SUPABASE_URL = os.getenv("SUPABASE_URL", "")
SUPABASE_SERVICE_KEY = os.getenv("SUPABASE_SECRET_KEY") or os.getenv(
    "SUPABASE_SERVICE_ROLE_KEY", ""
)
REVENUECAT_SECRET = os.getenv("REVENUECAT_WEBHOOK_SECRET", "")
STRIPE_WEBHOOK_SECRET = os.getenv("STRIPE_WEBHOOK_SECRET", "")
STRIPE_ENTERPRISE_PRICE_ID = os.getenv("STRIPE_ENTERPRISE_PRICE_ID", "")
stripe.api_key = os.getenv("STRIPE_SECRET_KEY", "")

billing_router = APIRouter(prefix="/api/v1", tags=["Auth & Billing"])
_supabase: Client | None = None


class AccountTypeUpdate(BaseModel):
    account_type: Literal["individual", "business"]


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
    return result.data is True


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


@billing_router.delete("/me/account", status_code=204)
async def delete_current_user(authorization: str | None = Header(default=None)):
    user = await get_current_user(authorization)
    try:
        get_supabase_client().auth.admin.delete_user(str(user.id))
    except AuthApiError as exc:
        raise HTTPException(
            status_code=502,
            detail="Nie udało się usunąć konta. Spróbuj ponownie później.",
        ) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(
            status_code=503,
            detail="Usługa usuwania konta jest chwilowo niedostępna.",
        ) from exc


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
            "account_type": account_type,
            "lifetime_monthly_cap": fallback_cap,
            "enterprise_trial_days": 7,
            "enterprise_trial_available": enterprise_trial_available,
        }

    return {
        **result.data,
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

    app_user_id = _required_user_uuid(event.get("app_user_id"))
    if app_user_id is None:
        return {"status": "ignored"}

    event_id = _required_event_id(event.get("id"))
    event_type = event.get("type")
    product_id = event.get("product_id", "")
    product_id_lower = product_id.lower() if isinstance(product_id, str) else ""

    if event_type in {"NON_RENEWING_PURCHASE", "INITIAL_PURCHASE"} and (
        "lifetime" in product_id_lower
    ):
        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            is_pro=True,
            is_lifetime=True,
        )
    elif event_type in {"NON_RENEWING_PURCHASE", "INITIAL_PURCHASE"} and (
        "single" in product_id_lower
    ):
        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            paid_credits=1,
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
            )
    elif event_type == "NON_RENEWING_PURCHASE" and "pack5" in product_id_lower:
        _apply_billing_event(
            provider="revenuecat",
            event_id=event_id,
            user_id=app_user_id,
            paid_credits=5,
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

    if event["type"] == "checkout.session.completed":
        session = event["data"]["object"]
        user_id = _required_user_uuid(session.get("client_reference_id"))
        if user_id:
            metadata = session.get("metadata") or {}
            plan_type = metadata.get("plan_type", "single")
            stripe_event_id = _required_event_id(event.get("id"))

            if plan_type == "enterprise":
                trial_applied = metadata.get("trial_applied") == "true"
                _apply_billing_event(
                    provider="stripe",
                    event_id=stripe_event_id,
                    user_id=user_id,
                    is_enterprise=True,
                    enterprise_trial_used=True if trial_applied else None,
                )
            elif plan_type == "lifetime":
                _apply_billing_event(
                    provider="stripe",
                    event_id=stripe_event_id,
                    user_id=user_id,
                    is_pro=True,
                    is_lifetime=True,
                )
            elif plan_type == "single":
                _apply_billing_event(
                    provider="stripe",
                    event_id=stripe_event_id,
                    user_id=user_id,
                    paid_credits=1,
                )
    elif event["type"] == "customer.subscription.deleted":
        subscription = event["data"]["object"]
        metadata = subscription.get("metadata") or {}
        if metadata.get("plan_type") == "enterprise":
            user_id = _required_user_uuid(metadata.get("user_id"))
            if user_id:
                _apply_billing_event(
                    provider="stripe",
                    event_id=_required_event_id(event.get("id")),
                    user_id=user_id,
                    is_enterprise=False,
                )

    return {"status": "ok"}
