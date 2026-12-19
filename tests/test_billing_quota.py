import io
import os
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi import HTTPException, UploadFile
from starlette.datastructures import Headers

import billing
import main
import httpx


class _Rpc:
    def __init__(self, data):
        self.data = data
        self.name = None
        self.params = None

    def execute(self):
        return SimpleNamespace(data=self.data)


class BillingQuotaTests(unittest.IsolatedAsyncioTestCase):
    def test_stripe_standard_cancel_and_renewal_follow_paid_period(self):
        user_id = "00000000-0000-0000-0000-000000000001"
        now = datetime.now(timezone.utc)
        cases = [
            ("active", True, now + timedelta(days=10), "std_1m"),
            ("active", False, now + timedelta(days=40), "std_1m"),
            ("canceled", False, now + timedelta(days=10), "std_1m"),
            ("canceled", False, now - timedelta(days=1), "free"),
        ]
        event = {
            "type": "customer.subscription.updated",
            "data": {"object": {"id": "sub-test", "metadata": {"plan_type": "standard"}}},
        }
        for status, cancel_at_period_end, period_end, expected_plan in cases:
            with self.subTest(status=status, period_end=period_end):
                subscription = {
                    "status": status,
                    "cancel_at_period_end": cancel_at_period_end,
                    "current_period_end": period_end.timestamp(),
                    "metadata": {"user_id": user_id, "plan_code": "std_1m"},
                    "customer": "cus-test",
                }
                rpc = MagicMock()
                rpc.execute.return_value = SimpleNamespace(data="updated")
                client = MagicMock()
                client.rpc.return_value = rpc
                with (
                    patch.object(billing.stripe.Subscription, "retrieve", return_value=subscription),
                    patch.object(billing, "get_supabase_client", return_value=client),
                ):
                    self.assertTrue(billing._sync_stripe_standard_subscription(event))
                params = client.rpc.call_args.args[1]
                self.assertEqual(params["p_plan"], expected_plan)
                self.assertEqual(
                    params["p_expires_at"],
                    None if expected_plan == "free" else period_end.isoformat(),
                )

    async def test_delayed_stripe_docx_payment_grants_credit_only_after_success(self):
        user_id = "00000000-0000-0000-0000-000000000001"
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        session = {
            "id": "cs-test",
            "client_reference_id": user_id,
            "payment_intent": "pi-test",
            "metadata": {"plan_type": "docx"},
            "amount_total": 200,
            "currency": "pln",
        }
        client = MagicMock()
        client.rpc.return_value.execute.return_value = SimpleNamespace(data="applied")
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event") as construct,
            patch.object(billing, "get_supabase_client", return_value=client),
            patch.object(billing, "log_business_event") as log_event,
        ):
            construct.return_value = {
                "id": "evt-completed",
                "type": "checkout.session.completed",
                "data": {"object": {**session, "payment_status": "unpaid"}},
            }
            self.assertEqual(await billing.stripe_webhook(request, "signature"), {"status": "ok"})
            client.rpc.assert_not_called()

            construct.return_value = {
                "id": "evt-paid",
                "type": "checkout.session.async_payment_succeeded",
                "data": {"object": {**session, "payment_status": "paid"}},
            }
            self.assertEqual(await billing.stripe_webhook(request, "signature"), {"status": "ok"})
            client.rpc.assert_called_once_with(
                "record_stripe_docx_purchase",
                {
                    "p_user_id": user_id,
                    "p_session_id": "cs-test",
                    "p_payment_intent_id": "pi-test",
                    "p_amount_total": 200,
                    "p_currency": "pln",
                },
            )
            client.rpc.return_value.execute.return_value = SimpleNamespace(data="duplicate")
            self.assertEqual(await billing.stripe_webhook(request, "signature"), {"status": "ok"})
            self.assertEqual(client.rpc.call_count, 2)
            log_event.assert_called_once()

    async def test_stripe_refund_webhook_uses_dedicated_reconciliation_rpc(self):
        event = {
            "id": "evt-refund",
            "type": "refund.updated",
            "created": 1_800_000_000,
            "livemode": False,
            "data": {"object": {
                "id": "re-test",
                "payment_intent": "pi-test",
                "charge": "ch-test",
                "amount": 200,
                "currency": "pln",
                "status": "succeeded",
            }},
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        rpc = MagicMock()
        rpc.execute.return_value = SimpleNamespace(data="applied")
        client = MagicMock()
        client.rpc.return_value = rpc
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.dict(os.environ, {"STRIPE_DOCX_REFUNDS_ENABLED": "true"}),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing, "get_supabase_client", return_value=client),
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        self.assertEqual(client.rpc.call_args.args[0], "reconcile_stripe_docx_refund")
        self.assertEqual(
            client.rpc.call_args.args[1],
            {
                "p_event_id": "evt-refund",
                "p_event_type": "refund.updated",
                "p_refund_id": "re-test",
                "p_payment_intent_id": "pi-test",
                "p_charge_id": "ch-test",
                "p_amount": 200,
                "p_currency": "pln",
                "p_status": "succeeded",
                "p_event_created": 1_800_000_000,
                "p_details": {
                    "refund_id": "re-test",
                    "payment_intent_id": "pi-test",
                    "charge_id": "ch-test",
                    "amount": 200,
                    "currency": "pln",
                    "status": "succeeded",
                    "event_created": 1_800_000_000,
                    "livemode": False,
                },
            },
        )

    async def test_paid_stripe_docx_without_payment_intent_is_queued_not_credited(self):
        user_id = "00000000-0000-0000-0000-000000000001"
        event = {
            "id": "evt-paid-without-intent",
            "type": "checkout.session.completed",
            "data": {"object": {
                "id": "cs-test",
                "client_reference_id": user_id,
                "payment_status": "paid",
                "amount_total": 200,
                "currency": "pln",
                "metadata": {"plan_type": "docx"},
            }},
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        rpc = MagicMock()
        rpc.execute.return_value = SimpleNamespace(data="queued")
        client = MagicMock()
        client.rpc.return_value = rpc
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing, "get_supabase_client", return_value=client),
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        self.assertEqual(
            client.rpc.call_args.args,
            (
                "queue_stripe_docx_reconciliation",
                {
                    "p_event_id": "evt-paid-without-intent",
                    "p_event_type": "checkout.session.completed",
                    "p_details": {
                        "reason": "missing_or_invalid_purchase_fields",
                        "session_id": "cs-test",
                        "user_id": user_id,
                        "payment_intent_id": None,
                        "amount_total": 200,
                        "currency": "pln",
                    },
                },
            ),
        )

    async def test_stripe_refund_webhook_fails_closed_when_disabled(self):
        event = {
            "id": "evt-refund",
            "type": "refund.updated",
            "data": {"object": {"id": "re-test"}},
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.dict(os.environ, {"STRIPE_DOCX_REFUNDS_ENABLED": "false"}),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing, "get_supabase_client") as database,
            self.assertRaises(HTTPException) as error,
        ):
            await billing.stripe_webhook(request, "signature")
        self.assertEqual(error.exception.status_code, 503)
        database.assert_not_called()

    async def test_stripe_manual_refund_case_is_acknowledged_after_queueing(self):
        event = {
            "id": "evt-partial-refund",
            "type": "refund.updated",
            "created": 1_800_000_001,
            "livemode": False,
            "data": {"object": {
                "id": "re-partial",
                "payment_intent": "pi-test",
                "charge": "ch-test",
                "amount": 100,
                "currency": "pln",
                "status": "succeeded",
            }},
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        rpc = MagicMock()
        rpc.execute.return_value = SimpleNamespace(data="manual")
        client = MagicMock()
        client.rpc.return_value = rpc
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.dict(os.environ, {"STRIPE_DOCX_REFUNDS_ENABLED": "true"}),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing, "get_supabase_client", return_value=client),
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        self.assertEqual(client.rpc.call_args.args[0], "reconcile_stripe_docx_refund")

    async def test_stripe_docx_checkout_stays_disabled_until_sandbox_verified(self):
        user = SimpleNamespace(id="00000000-0000-0000-0000-000000000001")
        with (
            patch.object(billing, "get_current_user", new_callable=AsyncMock, return_value=user),
            patch.dict(os.environ, {"STRIPE_DOCX_PURCHASE_ENABLED": "false"}),
            patch.object(billing.stripe.checkout.Session, "create") as create_session,
            self.assertRaises(HTTPException) as error,
        ):
            await billing.create_web_checkout(
                billing.WebCheckoutRequest(product="docx_single"),
                "Bearer test-token",
            )
        self.assertEqual(error.exception.status_code, 503)
        create_session.assert_not_called()

    def test_promotional_standard_subscription_renews_at_base_price(self):
        subscription = {
            "id": "sub-standard-12m",
            "items": {
                "data": [{
                    "id": "si-standard",
                    "quantity": 1,
                    "price": {
                        "currency": "pln",
                        "unit_amount": 14999,
                        "product": "prod-standard",
                        "recurring": {"interval": "month", "interval_count": 12},
                    },
                }]
            },
        }
        with (
            patch.object(billing.stripe.Price, "create", return_value={"id": "price-base"}) as create_price,
            patch.object(billing.stripe.Subscription, "modify") as modify_subscription,
        ):
            billing._set_standard_renewal_to_base_price(subscription, "std_12m")

        self.assertEqual(create_price.call_args.kwargs["unit_amount"], 30000)
        self.assertEqual(
            create_price.call_args.kwargs["recurring"],
            {"interval": "month", "interval_count": 12},
        )
        modify_subscription.assert_called_once_with(
            "sub-standard-12m",
            items=[{"id": "si-standard", "price": "price-base", "quantity": 1}],
            proration_behavior="none",
            idempotency_key="klero-standard-base-sub-standard-12m-std_12m-update",
        )

    def test_standard_subscription_already_at_base_price_is_unchanged(self):
        subscription = {
            "id": "sub-standard-3m",
            "items": {
                "data": [{
                    "id": "si-standard",
                    "price": {
                        "currency": "pln",
                        "unit_amount": 7500,
                        "product": "prod-standard",
                        "recurring": {"interval": "month", "interval_count": 3},
                    },
                }]
            },
        }
        with (
            patch.object(billing.stripe.Price, "create") as create_price,
            patch.object(billing.stripe.Subscription, "modify") as modify_subscription,
        ):
            billing._set_standard_renewal_to_base_price(subscription, "std_3m")

        create_price.assert_not_called()
        modify_subscription.assert_not_called()

    async def test_new_stripe_enterprise_checkout_is_disabled_by_default(self):
        with (
            patch.dict(os.environ, {"STRIPE_ENTERPRISE_CHECKOUT_ENABLED": ""}),
            patch.object(billing, "get_current_user", new_callable=AsyncMock) as user,
            patch.object(billing.stripe.checkout.Session, "create") as checkout,
            self.assertRaises(HTTPException) as error,
        ):
            user.return_value.id = "00000000-0000-0000-0000-000000000001"
            await billing.create_enterprise_stripe_checkout("Bearer test")
        self.assertEqual(error.exception.status_code, 503)
        checkout.assert_not_called()

    async def test_enterprise_stripe_events_are_queued_without_changing_access(self):
        events = [
            {"id": "evt-checkout", "type": "checkout.session.completed",
             "data": {"object": {"metadata": {"plan_type": "enterprise"},
                                 "subscription": "sub-old"}}},
            {"id": "evt-deleted", "type": "customer.subscription.deleted",
             "data": {"object": {"id": "sub-old", "metadata": {
                 "plan_type": "enterprise",
                 "user_id": "00000000-0000-0000-0000-000000000001"}}}},
        ]
        for event in events:
            request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
            rpc = _Rpc("queued")
            subscription = {
                "status": "paused",
                "metadata": {
                    "plan_type": "enterprise",
                    "user_id": "00000000-0000-0000-0000-000000000001",
                },
            }
            def rpc_call(name, params):
                rpc.name, rpc.params = name, params
                return rpc
            with (
                self.subTest(event=event["type"]),
                patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
                patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
                patch.object(billing.stripe.Subscription, "retrieve", return_value=subscription),
                patch.object(billing, "get_supabase_client", return_value=SimpleNamespace(rpc=rpc_call)),
                patch.object(billing, "_apply_billing_event") as apply,
                self.assertRaises(HTTPException) as error,
            ):
                await billing.stripe_webhook(request, "signature")
            self.assertEqual(error.exception.status_code, 503)
            self.assertEqual(rpc.name, "queue_stripe_enterprise_reconciliation")
            self.assertEqual(rpc.params["p_details"]["subscription_id"], "sub-old")
            apply.assert_not_called()

    async def test_resolved_stripe_enterprise_event_is_acknowledged(self):
        event = {"id": "evt-checkout", "type": "checkout.session.completed",
                 "data": {"object": {"metadata": {"plan_type": "enterprise"}}}}
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing, "get_supabase_client",
                         return_value=SimpleNamespace(rpc=lambda _name, _params: _Rpc("resolved"))),
            patch.object(billing, "_apply_billing_event") as apply,
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        apply.assert_not_called()

    async def test_active_stripe_enterprise_subscription_is_synchronized(self):
        event = {
            "id": "evt-enterprise-active",
            "type": "checkout.session.completed",
            "data": {"object": {
                "subscription": "sub-enterprise",
                "client_reference_id": "00000000-0000-0000-0000-000000000001",
                "metadata": {"plan_type": "enterprise"},
            }},
        }
        subscription = {
            "id": "sub-enterprise",
            "status": "active",
            "current_period_end": 1_800_000_000,
            "metadata": {
                "plan_type": "enterprise",
                "user_id": "00000000-0000-0000-0000-000000000001",
                "trial_applied": "true",
            },
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing.stripe.Subscription, "retrieve", return_value=subscription) as retrieve,
            patch.object(billing, "_apply_billing_event") as apply,
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        retrieve.assert_called_once_with("sub-enterprise")
        self.assertEqual(
            apply.call_args.kwargs,
            {
                "provider": "stripe",
                "event_id": "evt-enterprise-active",
                "user_id": "00000000-0000-0000-0000-000000000001",
                "is_enterprise": True,
                "enterprise_expires_at": datetime.fromtimestamp(
                    1_800_000_000, tz=timezone.utc
                ).isoformat(),
                "enterprise_trial_used": True,
            },
        )

    async def test_stripe_past_due_preserves_existing_paid_period(self):
        event = {
            "id": "evt-enterprise-past-due",
            "type": "customer.subscription.updated",
            "data": {"object": {
                "id": "sub-enterprise",
                "metadata": {"plan_type": "enterprise"},
            }},
        }
        subscription = {
            "id": "sub-enterprise",
            "status": "past_due",
            "current_period_end": 1_800_000_000,
            "metadata": {
                "plan_type": "enterprise",
                "user_id": "00000000-0000-0000-0000-000000000001",
            },
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing.stripe.Subscription, "retrieve", return_value=subscription),
            patch.object(billing, "_apply_billing_event") as apply,
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        apply.assert_not_called()

    async def test_stripe_deleted_subscription_keeps_access_to_period_end(self):
        event = {
            "id": "evt-enterprise-deleted",
            "type": "customer.subscription.deleted",
            "data": {"object": {
                "id": "sub-enterprise",
                "metadata": {"plan_type": "enterprise"},
            }},
        }
        period_end = datetime.now(timezone.utc).timestamp() + 3600
        subscription = {
            "id": "sub-enterprise",
            "status": "canceled",
            "current_period_end": period_end,
            "metadata": {
                "plan_type": "enterprise",
                "user_id": "00000000-0000-0000-0000-000000000001",
            },
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing.stripe.Subscription, "retrieve", return_value=subscription),
            patch.object(billing, "_apply_billing_event") as apply,
        ):
            result = await billing.stripe_webhook(request, "signature")
        self.assertEqual(result, {"status": "ok"})
        self.assertTrue(apply.call_args.kwargs["is_enterprise"])
        self.assertEqual(
            apply.call_args.kwargs["enterprise_expires_at"],
            datetime.fromtimestamp(period_end, tz=timezone.utc).isoformat(),
        )

    async def test_legacy_stripe_checkout_is_not_queued(self):
        event = {
            "id": "evt-lifetime", "type": "checkout.session.completed",
            "data": {"object": {
                "client_reference_id": "00000000-0000-0000-0000-000000000001",
                "metadata": {"plan_type": "lifetime"},
            }},
        }
        request = SimpleNamespace(body=AsyncMock(return_value=b"test"))
        with (
            patch.object(billing, "STRIPE_WEBHOOK_SECRET", "test-secret"),
            patch.object(billing.stripe.Webhook, "construct_event", return_value=event),
            patch.object(billing, "_apply_billing_event") as apply,
            patch.object(billing, "_queue_stripe_enterprise_reconciliation") as queue,
        ):
            self.assertEqual(await billing.stripe_webhook(request, "signature"), {"status": "ok"})
        apply.assert_called_once()
        queue.assert_not_called()

    def test_consume_quota_calls_the_atomic_rpc(self):
        rpc = _Rpc(
            {
                "allowed": True,
                "plan": "standard",
                "period": "2026-12-01",
                "reservation_id": "00000000-0000-0000-0000-000000000002",
                "remaining": 9,
            }
        )
        client = SimpleNamespace(
            rpc=lambda name, params: (
                setattr(rpc, "name", name),
                setattr(rpc, "params", params),
                rpc,
            )[2]
        )

        with patch.object(billing, "get_supabase_client", return_value=client):
            result = billing.consume_quota(
                "00000000-0000-0000-0000-000000000001",
                "analysis",
            )

        self.assertEqual(rpc.name, "consume_quota")
        self.assertEqual(rpc.params["p_action"], "analysis")
        self.assertEqual(result["remaining"], 9)

    def test_reserve_docx_draft_uses_dedicated_rpc(self):
        rpc = _Rpc({
            "allowed": True,
            "plan": "standard",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
            "expires_at": "2026-12-01T01:00:00+00:00",
        })
        client = SimpleNamespace(
            rpc=lambda name, params: (
                setattr(rpc, "name", name),
                setattr(rpc, "params", params),
                rpc,
            )[2]
        )

        with patch.object(billing, "get_supabase_client", return_value=client):
            result = billing.reserve_docx_draft(
                "00000000-0000-0000-0000-000000000001"
            )

        self.assertEqual(rpc.name, "reserve_docx_draft")
        self.assertEqual(
            rpc.params,
            {"p_user_id": "00000000-0000-0000-0000-000000000001"},
        )
        self.assertEqual(result["reservation_id"], rpc.data["reservation_id"])

    def test_complete_docx_reservation_maps_expiry(self):
        client = SimpleNamespace(
            rpc=lambda _name, _params: _Rpc({
                "completed": False,
                "reason": "expired",
            })
        )
        with (
            patch.object(billing, "get_supabase_client", return_value=client),
            self.assertRaises(HTTPException) as error,
        ):
            billing.complete_docx_reservation(
                "00000000-0000-0000-0000-000000000001",
                "00000000-0000-0000-0000-000000000002",
            )

        self.assertEqual(error.exception.status_code, 409)
        self.assertEqual(error.exception.detail, "DOCX_RESERVATION_EXPIRED")

    def test_consume_quota_maps_exhausted_limit_to_payment_error(self):
        rpc = _Rpc({"allowed": False, "reason": "quota_exceeded"})
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)

        with patch.object(billing, "get_supabase_client", return_value=client):
            with self.assertRaises(HTTPException) as error:
                billing.consume_quota(
                    "00000000-0000-0000-0000-000000000001",
                    "analysis",
                )

        self.assertEqual(error.exception.status_code, 402)

    def test_docx_quota_exhaustion_is_distinct_from_payment_required(self):
        rpc = _Rpc({"allowed": False, "reason": "quota_exceeded"})
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)
        with patch.object(billing, "get_supabase_client", return_value=client):
            with self.assertRaises(HTTPException) as error:
                billing.consume_quota(
                    "00000000-0000-0000-0000-000000000001", "docx"
                )
        self.assertEqual(error.exception.status_code, 402)
        self.assertEqual(error.exception.detail, "DOCX_QUOTA_EXCEEDED")

    def test_missing_docx_credit_still_reports_payment_required(self):
        rpc = _Rpc({"allowed": False, "reason": "docx_payment_required"})
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)
        with patch.object(billing, "get_supabase_client", return_value=client):
            with self.assertRaises(HTTPException) as error:
                billing.consume_quota(
                    "00000000-0000-0000-0000-000000000001", "docx"
                )
        self.assertEqual(error.exception.detail, "DOCX_PAYMENT_REQUIRED")

    def test_inconsistent_docx_balance_is_reported_as_unavailable(self):
        client = SimpleNamespace(
            rpc=lambda _name, _params: _Rpc({
                "allowed": False, "reason": "docx_integrity_error"
            })
        )
        with (
            patch.object(billing, "get_supabase_client", return_value=client),
            self.assertRaises(HTTPException) as error,
        ):
            billing.consume_quota("00000000-0000-0000-0000-000000000001", "docx")
        self.assertEqual(error.exception.status_code, 503)

    def test_startup_promotion_uses_polish_calendar_dates(self):
        cases = [
            (datetime(2026, 12, 11, 22, 59, tzinfo=timezone.utc), False),
            (datetime(2026, 12, 11, 23, tzinfo=timezone.utc), True),
            (datetime(2027, 6, 11, 21, 59, tzinfo=timezone.utc), True),
            (datetime(2027, 6, 11, 22, tzinfo=timezone.utc), False),
        ]
        for moment, expected in cases:
            with self.subTest(moment=moment):
                self.assertEqual(billing.standard_promotion_active(moment), expected)

    async def test_test_panel_only_shows_promotional_prices_during_promotion(self):
        for active in (True, False):
            with self.subTest(active=active), patch.object(
                main, "standard_promotion_active", return_value=active
            ):
                html = await main.test_ui()
            self.assertEqual("64,99 zł" in html, active)
            self.assertEqual("104,99 zł" in html, active)
            self.assertEqual("149,99 zł" in html, active)

    async def test_test_panel_requests_full_draft_separately(self):
        html = await main.test_ui()
        analysis_flow = html.split(
            "document.getElementById('generateDraftBtn').addEventListener",
            1,
        )[0]

        self.assertIn("fetch('/api/v1/generate-draft'", html)
        self.assertNotIn("data.projekt_pisma", analysis_flow)

    async def test_promo_status_keeps_legacy_and_standard_promotions_separate(self):
        profile = MagicMock()
        profile.select.return_value.eq.return_value.maybe_single.return_value.execute.return_value.data = {
            "account_type": "individual",
        }
        config = MagicMock()
        config.select.return_value.eq.return_value.maybe_single.return_value.execute.return_value.data = {
            "promo_active": True,
        }
        client = SimpleNamespace(
            table=lambda name: profile if name == "user_profiles" else config
        )
        with (
            patch.object(billing, "get_current_user", new_callable=AsyncMock) as user,
            patch.object(billing, "get_supabase_client", return_value=client),
            patch.object(billing, "standard_promotion_active", return_value=False),
        ):
            user.return_value.id = "00000000-0000-0000-0000-000000000001"
            result = await billing.get_promo_status("Bearer test")
        self.assertTrue(result["promo_active"])
        self.assertFalse(result["standard_promo_active"])
        self.assertEqual(result["standard_promo_starts_at"], "2026-12-11T23:00:00+00:00")
        self.assertEqual(result["standard_promo_ends_at"], "2027-06-11T22:00:00+00:00")

    def test_legacy_credit_requires_a_reservation_id(self):
        rpc = _Rpc({
            "allowed": True,
            "plan": "legacy_credit",
            "period": "2026-12-01",
        })
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)

        with patch.object(billing, "get_supabase_client", return_value=client):
            with self.assertRaises(HTTPException) as error:
                billing.consume_quota(
                    "00000000-0000-0000-0000-000000000001",
                    "analysis",
                )

        self.assertEqual(error.exception.status_code, 500)

    def test_standard_quota_requires_a_reservation_id(self):
        rpc = _Rpc({
            "allowed": True,
            "plan": "standard",
            "period": "2026-12-01",
        })
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)
        with patch.object(billing, "get_supabase_client", return_value=client):
            with self.assertRaises(HTTPException) as error:
                billing.consume_quota(
                    "00000000-0000-0000-0000-000000000001",
                    "analysis",
                )
        self.assertEqual(error.exception.status_code, 500)

    async def test_unimplemented_products_do_not_grant_old_credits(self):
        for product in (
            "klero_docx_single_2pln",
            "klero_std_1m",
            "klero_std_3m",
            "klero_std_6m",
            "klero_std_12m",
        ):
            request = SimpleNamespace(json=unittest.mock.AsyncMock(return_value={
                "event": {
                    "id": "test-event",
                    "type": "NON_RENEWING_PURCHASE",
                    "app_user_id": "00000000-0000-0000-0000-000000000001",
                    "product_id": product,
                }
            }))
            with (
                self.subTest(product=product),
                patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
                patch.dict(os.environ, {
                    "REVENUECAT_STANDARD_SYNC_ENABLED": "false",
                    "REVENUECAT_DOCX_PURCHASE_ENABLED": "false",
                }),
                patch.object(billing, "_apply_billing_event") as apply,
                self.assertRaises(HTTPException) as error,
            ):
                await billing.revenuecat_webhook(request, "Bearer test-secret")
            self.assertEqual(error.exception.status_code, 503)
            apply.assert_not_called()

    async def test_docx_purchase_uses_dedicated_transaction_rpc(self):
        event = {
            "id": "test-event",
            "type": "NON_RENEWING_PURCHASE",
            "app_user_id": "00000000-0000-0000-0000-000000000001",
            "product_id": "klero_docx_single_2pln",
            "environment": "SANDBOX",
            "store": "TEST_STORE",
            "transaction_id": "transaction-1",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        rpc = _Rpc("applied")
        def rpc_call(name, params):
            rpc.name, rpc.params = name, params
            return rpc
        client = SimpleNamespace(rpc=rpc_call)
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "get_supabase_client", return_value=client),
            patch.object(billing, "_apply_billing_event") as legacy,
        ):
            result = await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(result["status"], "ok")
        self.assertEqual(rpc.name, "record_revenuecat_docx_purchase")
        self.assertEqual(rpc.params["p_transaction_id"], "transaction-1")
        self.assertNotIn("p_paid_credits", rpc.params)
        legacy.assert_not_called()

    def test_docx_refund_is_not_silently_acknowledged(self):
        with patch.dict(os.environ, {"REVENUECAT_DOCX_PURCHASE_ENABLED": "true"}):
            with self.assertRaises(HTTPException) as error:
                billing._record_revenuecat_docx_purchase({"type": "CANCELLATION"})
        self.assertEqual(error.exception.status_code, 503)

    def test_docx_purchase_rejects_mixed_environments(self):
        with patch.dict(os.environ, {
            "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
            "REVENUECAT_DOCX_ENVIRONMENT": "PRODUCTION",
        }):
            with self.assertRaises(HTTPException) as error:
                billing._record_revenuecat_docx_purchase({
                    "type": "NON_RENEWING_PURCHASE", "environment": "SANDBOX",
                })
        self.assertEqual(error.exception.status_code, 503)

    def test_standard_snapshot_preserves_cancelled_access_and_grace_period(self):
        snapshot = {
            "request_date_ms": 1798761600000,
            "subscriber": {
                "subscriptions": {
                    "klero_std_1m": {
                        "is_sandbox": False,
                        "expires_date": "2027-01-15T00:00:00Z",
                        "grace_period_expires_date": "2027-01-20T00:00:00Z",
                        "refunded_at": None,
                        "unsubscribe_detected_at": "2026-12-20T00:00:00Z",
                    },
                },
            },
        }
        _, plan, expires = billing._standard_from_revenuecat_snapshot(
            snapshot, "PRODUCTION"
        )
        self.assertEqual(plan, "std_1m")
        self.assertEqual(expires, "2027-01-20T00:00:00+00:00")
        snapshot["subscriber"]["subscriptions"]["klero_std_1m"]["refunded_at"] = (
            "2027-01-01T00:00:00Z"
        )
        self.assertEqual(
            billing._standard_from_revenuecat_snapshot(snapshot, "PRODUCTION")[1:],
            ("free", None),
        )

    def test_standard_snapshot_rejects_mixed_environments(self):
        snapshot = {
            "request_date_ms": 1798761600000,
            "subscriber": {
                "subscriptions": {
                    "klero_std_1m": {
                        "is_sandbox": True,
                        "expires_date": "2027-02-01T00:00:00Z",
                        "refunded_at": None,
                    }
                }
            },
        }
        with self.assertRaises(ValueError):
            billing._standard_from_revenuecat_snapshot(snapshot, "PRODUCTION")

    async def test_standard_google_base_plan_triggers_snapshot_sync(self):
        request = SimpleNamespace(json=AsyncMock(return_value={
            "event": {
                "id": "test-event",
                "type": "CANCELLATION",
                "product_id": "klero_std_1m:monthly",
                "app_user_id": "00000000-0000-0000-0000-000000000001",
                "event_timestamp_ms": 1798761600000,
                "environment": "SANDBOX",
            }
        }))
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_STANDARD_SYNC_ENABLED": "true",
                "REVENUECAT_STANDARD_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "_sync_revenuecat_standard", new_callable=AsyncMock) as sync,
        ):
            result = await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(result["status"], "ok")
        sync.assert_awaited_once_with(
            "00000000-0000-0000-0000-000000000001", 1798761600000
        )

    async def test_sandbox_event_does_not_change_production_entitlements(self):
        request = SimpleNamespace(json=AsyncMock(return_value={
            "event": {
                "id": "test-event",
                "product_id": "klero_std_1m",
                "environment": "SANDBOX",
            }
        }))
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_STANDARD_SYNC_ENABLED": "true",
                "REVENUECAT_STANDARD_ENVIRONMENT": "PRODUCTION",
            }),
            patch.object(billing, "_sync_revenuecat_standard", new_callable=AsyncMock) as sync,
        ):
            result = await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(result["status"], "ignored")
        sync.assert_not_awaited()

    async def test_transfer_requires_manual_reconciliation(self):
        rpc = _Rpc("queued")
        def rpc_call(name, params):
            rpc.name, rpc.params = name, params
            return rpc
        client = SimpleNamespace(rpc=rpc_call)
        request = SimpleNamespace(json=AsyncMock(return_value={
            "event": {
                "id": "test-event",
                "type": "TRANSFER",
                "transferred_from": ["old-user"],
                "transferred_to": ["new-user"],
                "subscriber_attributes": {"private": "do not persist"},
            }
        }))
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.object(billing, "get_supabase_client", return_value=client),
            patch.object(billing, "_sync_revenuecat_standard", new_callable=AsyncMock) as sync,
            self.assertRaises(HTTPException) as error,
        ):
            await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(error.exception.status_code, 503)
        self.assertEqual(rpc.name, "queue_revenuecat_reconciliation")
        self.assertEqual(rpc.params["p_details"]["transferred_to"], ["new-user"])
        self.assertNotIn("subscriber_attributes", rpc.params["p_details"])
        sync.assert_not_awaited()

    async def test_docx_refund_is_persisted_even_when_purchase_is_disabled(self):
        event = {
            "id": "refund-event",
            "type": "CANCELLATION",
            "product_id": "klero_docx_single_2pln",
            "transaction_id": "purchase-id",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        rpc = _Rpc("queued")
        client = SimpleNamespace(rpc=lambda _name, _params: rpc)
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {"REVENUECAT_DOCX_PURCHASE_ENABLED": "false"}),
            patch.object(billing, "get_supabase_client", return_value=client),
            patch.object(billing, "_record_revenuecat_docx_purchase") as purchase,
            self.assertRaises(HTTPException) as error,
        ):
            await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(error.exception.status_code, 503)
        purchase.assert_not_called()

    async def test_unused_docx_refund_is_applied_after_queueing(self):
        event = {
            "id": "refund-event",
            "type": "CANCELLATION",
            "product_id": "klero_docx_single_2pln",
            "transaction_id": "purchase-id",
            "app_user_id": "00000000-0000-0000-0000-000000000001",
            "environment": "SANDBOX",
            "store": "TEST_STORE",
            "cancel_reason": "CUSTOMER_SUPPORT",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        calls = []
        def rpc_call(name, params):
            calls.append((name, params))
            return _Rpc("queued" if name == "queue_revenuecat_reconciliation" else "applied")
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "get_supabase_client", return_value=SimpleNamespace(rpc=rpc_call)),
        ):
            result = await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(result, {"status": "ok"})
        self.assertEqual([name for name, _ in calls], [
            "queue_revenuecat_reconciliation", "refund_unused_revenuecat_docx"
        ])

    async def test_used_docx_refund_remains_pending(self):
        event = {
            "id": "refund-event", "type": "CANCELLATION",
            "product_id": "klero_docx_single_2pln", "transaction_id": "purchase-id",
            "app_user_id": "00000000-0000-0000-0000-000000000001",
            "environment": "SANDBOX", "store": "TEST_STORE",
            "cancel_reason": "CUSTOMER_SUPPORT",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        def rpc_call(name, _params):
            return _Rpc("queued" if name == "queue_revenuecat_reconciliation" else "manual")
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "get_supabase_client", return_value=SimpleNamespace(rpc=rpc_call)),
            self.assertRaises(HTTPException) as error,
        ):
            await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(error.exception.status_code, 503)

    async def test_reversal_restores_only_through_transaction_rpc(self):
        event = {
            "id": "reversal-event", "type": "REFUND_REVERSED",
            "product_id": "klero_docx_single_2pln", "transaction_id": "purchase-id",
            "app_user_id": "00000000-0000-0000-0000-000000000001",
            "environment": "SANDBOX", "store": "TEST_STORE",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        calls = []
        def rpc_call(name, params):
            calls.append((name, params))
            return _Rpc("queued" if name == "queue_revenuecat_reconciliation" else "applied")
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "get_supabase_client", return_value=SimpleNamespace(rpc=rpc_call)),
        ):
            result = await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(result, {"status": "ok"})
        self.assertEqual([name for name, _ in calls], [
            "queue_revenuecat_reconciliation", "restore_reversed_revenuecat_docx"
        ])

    async def test_ambiguous_reversal_is_left_for_manual_review(self):
        event = {
            "id": "reversal-event", "type": "REFUND_REVERSED",
            "product_id": "klero_docx_single_2pln", "transaction_id": "purchase-id",
            "app_user_id": "00000000-0000-0000-0000-000000000001",
            "environment": "SANDBOX", "store": "TEST_STORE",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        def rpc_call(name, _params):
            return _Rpc("queued" if name == "queue_revenuecat_reconciliation" else "manual")
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "get_supabase_client", return_value=SimpleNamespace(rpc=rpc_call)),
            self.assertRaises(HTTPException) as error,
        ):
            await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(error.exception.status_code, 503)

    def test_refund_from_other_environment_never_changes_credit(self):
        with (
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "PRODUCTION",
            }),
            patch.object(billing, "get_supabase_client") as client,
        ):
            applied = billing._reconcile_revenuecat_docx_refund({
                "type": "CANCELLATION", "environment": "SANDBOX",
                "cancel_reason": "CUSTOMER_SUPPORT",
                "store": "TEST_STORE",
            })
        self.assertFalse(applied)
        client.assert_not_called()

    def test_non_refund_cancellation_is_left_for_manual_review(self):
        with (
            patch.dict(os.environ, {
                "REVENUECAT_DOCX_PURCHASE_ENABLED": "true",
                "REVENUECAT_DOCX_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing, "get_supabase_client") as client,
        ):
            applied = billing._reconcile_revenuecat_docx_refund({
                "type": "CANCELLATION", "environment": "SANDBOX",
                "cancel_reason": "UNSUBSCRIBE",
                "store": "TEST_STORE",
            })
        self.assertFalse(applied)
        client.assert_not_called()

    async def test_resolved_reconciliation_retry_is_acknowledged(self):
        event = {
            "id": "refund-event",
            "type": "REFUND_REVERSED",
            "product_id": "klero_docx_single_2pln",
        }
        request = SimpleNamespace(json=AsyncMock(return_value={"event": event}))
        client = SimpleNamespace(rpc=lambda _name, _params: _Rpc("resolved"))
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.object(billing, "get_supabase_client", return_value=client),
        ):
            result = await billing.revenuecat_webhook(request, "Bearer test-secret")
        self.assertEqual(result, {"status": "ok"})

    def test_reconciliation_conflict_is_not_acknowledged(self):
        client = SimpleNamespace(rpc=lambda _name, _params: _Rpc("conflict"))
        with (
            patch.object(billing, "get_supabase_client", return_value=client),
            self.assertRaises(HTTPException) as error,
        ):
            billing._queue_revenuecat_reconciliation({
                "id": "event", "type": "TRANSFER"
            })
        self.assertEqual(error.exception.status_code, 503)

    def test_reconciliation_storage_failure_is_not_acknowledged(self):
        client = SimpleNamespace(rpc=MagicMock(side_effect=httpx.ConnectError("offline")))
        with (
            patch.object(billing, "get_supabase_client", return_value=client),
            self.assertRaises(HTTPException) as error,
        ):
            billing._queue_revenuecat_reconciliation({
                "id": "event", "type": "TRANSFER"
            })
        self.assertEqual(error.exception.status_code, 503)

    async def test_untrusted_webhook_cannot_enqueue_reconciliation(self):
        request = SimpleNamespace(json=AsyncMock())
        with (
            patch.object(billing, "REVENUECAT_SECRET", "test-secret"),
            patch.object(billing, "_queue_revenuecat_reconciliation") as queue,
            self.assertRaises(HTTPException) as error,
        ):
            await billing.revenuecat_webhook(request, "Bearer wrong-secret")
        self.assertEqual(error.exception.status_code, 401)
        queue.assert_not_called()
        request.json.assert_not_awaited()

    async def test_revenuecat_snapshot_is_checked_before_database_update(self):
        payload = {
            "request_date_ms": 1798761600000,
            "subscriber": {"subscriptions": {}},
        }
        response = httpx.Response(
            200, json=payload, request=httpx.Request("GET", "https://example.invalid")
        )
        client = MagicMock()
        client.__aenter__ = AsyncMock(return_value=client)
        client.__aexit__ = AsyncMock(return_value=None)
        client.get = AsyncMock(return_value=response)
        rpc = _Rpc("updated")
        database = SimpleNamespace(rpc=lambda _name, _params: rpc)
        with (
            patch.dict(os.environ, {
                "REVENUECAT_API_SECRET": "test-only",
                "REVENUECAT_STANDARD_ENVIRONMENT": "SANDBOX",
            }),
            patch.object(billing.httpx, "AsyncClient", return_value=client),
            patch.object(billing, "get_supabase_client", return_value=database),
        ):
            await billing._sync_revenuecat_standard(
                "00000000-0000-0000-0000-000000000001", 1798761600000
            )
            with self.assertRaises(HTTPException) as error:
                await billing._sync_revenuecat_standard(
                    "00000000-0000-0000-0000-000000000001", 1798761600001
                )
        self.assertEqual(error.exception.status_code, 503)

    def test_legacy_credit_release_passes_reservation_id(self):
        rpc = _Rpc({"released": True})

        def rpc_call(name, params):
            rpc.name = name
            rpc.params = params
            return rpc

        client = SimpleNamespace(rpc=rpc_call)
        with patch.object(billing, "get_supabase_client", return_value=client):
            released = billing.release_quota(
                user_id="00000000-0000-0000-0000-000000000001",
                action="analysis",
                plan="legacy_credit",
                period="2026-12-01",
                reservation_id="00000000-0000-0000-0000-000000000002",
            )

        self.assertTrue(released)
        self.assertEqual(rpc.name, "release_quota")
        self.assertEqual(
            rpc.params["p_reservation_id"],
            "00000000-0000-0000-0000-000000000002",
        )

    def test_analysis_failure_releases_legacy_credit_reservation(self):
        reservation = {
            "plan": "legacy_credit",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
        }

        with patch.object(main, "release_quota", return_value=True) as release:
            main._release_quota_after_failure(
                user_id="00000000-0000-0000-0000-000000000001",
                action="analysis",
                reservation=reservation,
            )

        release.assert_called_once_with(
            user_id="00000000-0000-0000-0000-000000000001",
            action="analysis",
            plan="legacy_credit",
            period="2026-12-01",
            reservation_id="00000000-0000-0000-0000-000000000002",
        )

    async def test_analysis_failure_releases_reserved_quota(self):
        upload = UploadFile(
            filename="document.pdf",
            file=io.BytesIO(b"pdf"),
            headers=Headers({"content-type": "application/pdf"}),
        )
        reservation = {
            "allowed": True,
            "plan": "standard",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
            "remaining": 9,
        }

        with (
            patch.object(main, "consume_quota", return_value=reservation),
            patch.object(main, "release_quota", return_value=True) as release,
            patch.object(main, "client", None),
            patch.object(main, "get_genai_client", side_effect=RuntimeError("test")),
        ):
            with self.assertRaises(HTTPException) as error:
                await main.analyze_document(
                    file=upload,
                    tone="formalny",
                    dodatkowy_kontekst="",
                    user=SimpleNamespace(
                        id="00000000-0000-0000-0000-000000000001"
                    ),
                )

        self.assertEqual(error.exception.status_code, 502)
        release.assert_called_once_with(
            user_id="00000000-0000-0000-0000-000000000001",
            action="analysis",
            plan="standard",
            period="2026-12-01",
            reservation_id="00000000-0000-0000-0000-000000000002",
        )

    async def test_docx_failure_releases_reserved_quota(self):
        data = main.ExportDocxRequest(
            miejscowosc_i_data="Warszawa",
            nadawca_dane="Jan Kowalski",
            adresat_dane="Urząd",
            znak_sprawy="ABC",
            tytul_pisma="Pismo",
            tresc_wlasciwa="Treść",
        )
        reservation = {
            "allowed": True,
            "plan": "free",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
            "remaining": 0,
        }

        with (
            patch.object(main, "consume_quota", return_value=reservation),
            patch.object(main, "release_quota", return_value=True) as release,
            patch.object(
                main,
                "_generate_docx_response",
                side_effect=RuntimeError("test"),
            ),
        ):
            with self.assertRaises(HTTPException) as error:
                await main.export_docx(
                    data=data,
                    user=SimpleNamespace(
                        id="00000000-0000-0000-0000-000000000001"
                    ),
                )

        self.assertEqual(error.exception.status_code, 502)
        release.assert_called_once_with(
            user_id="00000000-0000-0000-0000-000000000001",
            action="docx",
            plan="free",
            period="2026-12-01",
            reservation_id="00000000-0000-0000-0000-000000000002",
        )

    async def test_analysis_response_contains_summary_without_draft(self):
        upload = UploadFile(
            filename="document.pdf",
            file=io.BytesIO(b"pdf"),
            headers=Headers({"content-type": "application/pdf"}),
        )
        response = SimpleNamespace(
            text=(
                '{"metadane":{"nadawca":"Urząd","sygnatura":"ABC",'
                '"data_pisma":"Nieczytelna","rodzaj_pisma":"Wezwanie",'
                '"pilnosc":"ŚREDNIA"},"terminy_i_ryzyka":'
                '{"termin_odpowiedzi":"14 dni od doręczenia",'
                '"rygor_prawomocnosci_lub_kary":"Brak reakcji może mieć skutki."},'
                '"tlumaczenie_na_ludzki":{"sedno_sprawy":"Opis sprawy.",'
                '"co_musisz_zrobic_teraz":"Sprawdź datę doręczenia."},'
                '"audyt_bledow_i_hakow":[],"rekomendowana_strategia":'
                '{"wybrany_kierunek":"Uzupełnij dane",'
                '"uzasadnienie_strategii":"Brakuje informacji."}}'
            ),
            usage_metadata=None,
            model_version="test-model",
        )
        client = SimpleNamespace(
            models=SimpleNamespace(
                generate_content=MagicMock(return_value=response)
            )
        )
        reservation = {
            "plan": "free",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
        }

        with (
            patch.object(main, "consume_quota", return_value=reservation),
            patch.object(main, "client", client),
            patch.object(main, "log_business_event"),
        ):
            result = await main.analyze_document(
                file=upload,
                tone="formalny",
                dodatkowy_kontekst="",
                user=SimpleNamespace(
                    id="00000000-0000-0000-0000-000000000001"
                ),
            )

        self.assertNotIn("projekt_pisma", result.model_dump())
        self.assertNotIn("projekt_pisma", response.text)

    async def test_draft_generation_holds_docx_reservation_until_export(self):
        upload = UploadFile(
            filename="document.pdf",
            file=io.BytesIO(b"pdf"),
            headers=Headers({"content-type": "application/pdf"}),
        )
        response = SimpleNamespace(
            text=(
                '{"tytul_pisma":"Pismo","miejscowosc_i_data":"[MIEJSCOWOŚĆ], '
                'dnia [DATA] r.","nadawca_dane":"[DANE NADAWCY]",'
                '"adresat_dane":"Urząd","znak_sprawy":"ABC",'
                '"tresc_wlasciwa":"Treść projektu",'
                '"brakujace_informacje_do_uzupelnienia":[]}'
            ),
            usage_metadata=None,
            model_version="test-model",
        )
        reservation = {
            "plan": "free",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
        }
        calls = []
        client = SimpleNamespace(
            models=SimpleNamespace(
                generate_content=MagicMock(
                    side_effect=lambda **_: (
                        calls.append("generate"),
                        response,
                    )[1]
                )
            )
        )

        with (
            patch.object(
                main,
                "reserve_docx_draft",
                side_effect=lambda user_id: calls.append("reserve") or reservation,
            ) as reserve,
            patch.object(main, "release_quota", return_value=True) as release,
            patch.object(main, "client", client),
            patch.object(main, "log_business_event"),
        ):
            result = await main.generate_draft(
                file=upload,
                tone="formalny",
                dodatkowy_kontekst="",
                user=SimpleNamespace(
                    id="00000000-0000-0000-0000-000000000001"
                ),
            )

        self.assertEqual(calls, ["reserve", "generate"])
        reserve.assert_called_once_with("00000000-0000-0000-0000-000000000001")
        release.assert_not_called()
        self.assertEqual(result.projekt_pisma.tresc_wlasciwa, "Treść projektu")
        self.assertEqual(
            str(result.reservation_id),
            "00000000-0000-0000-0000-000000000002",
        )

    async def test_draft_generation_does_not_call_ai_without_docx_entitlement(self):
        upload = UploadFile(
            filename="document.pdf",
            file=io.BytesIO(b"pdf"),
            headers=Headers({"content-type": "application/pdf"}),
        )
        generate_content = MagicMock()
        client = SimpleNamespace(
            models=SimpleNamespace(generate_content=generate_content)
        )

        with (
            patch.object(
                main,
                "reserve_docx_draft",
                side_effect=HTTPException(
                    status_code=402,
                    detail="DOCX_PAYMENT_REQUIRED",
                ),
            ),
            patch.object(main, "client", client),
        ):
            with self.assertRaises(HTTPException) as error:
                await main.generate_draft(
                    file=upload,
                    tone="formalny",
                    dodatkowy_kontekst="",
                    user=SimpleNamespace(
                        id="00000000-0000-0000-0000-000000000001"
                    ),
                )

        self.assertEqual(error.exception.status_code, 402)
        generate_content.assert_not_called()

    async def test_failed_draft_generation_releases_docx_reservation(self):
        upload = UploadFile(
            filename="document.pdf",
            file=io.BytesIO(b"pdf"),
            headers=Headers({"content-type": "application/pdf"}),
        )
        reservation = {
            "plan": "standard",
            "period": "2026-12-01",
            "reservation_id": "00000000-0000-0000-0000-000000000002",
        }

        with (
            patch.object(main, "reserve_docx_draft", return_value=reservation),
            patch.object(main, "release_quota", return_value=True) as release,
            patch.object(main, "client", None),
            patch.object(main, "get_genai_client", side_effect=RuntimeError("test")),
        ):
            with self.assertRaises(HTTPException) as error:
                await main.generate_draft(
                    file=upload,
                    tone="formalny",
                    dodatkowy_kontekst="",
                    user=SimpleNamespace(
                        id="00000000-0000-0000-0000-000000000001"
                    ),
                )

        self.assertEqual(error.exception.status_code, 502)
        release.assert_called_once_with(
            user_id="00000000-0000-0000-0000-000000000001",
            action="docx",
            plan="standard",
            period="2026-12-01",
            reservation_id="00000000-0000-0000-0000-000000000002",
        )

    async def test_reserved_docx_export_finalizes_without_consuming_again(self):
        data = main.ExportDocxRequest(
            miejscowosc_i_data="Warszawa",
            nadawca_dane="Jan Kowalski",
            adresat_dane="Urząd",
            znak_sprawy="ABC",
            tytul_pisma="Pismo",
            tresc_wlasciwa="Treść",
            reservation_id="00000000-0000-0000-0000-000000000002",
        )
        response = MagicMock()

        with (
            patch.object(main, "consume_quota") as consume,
            patch.object(main, "_generate_docx_response", return_value=response),
            patch.object(main, "complete_docx_reservation") as complete,
        ):
            result = await main.export_docx(
                data=data,
                user=SimpleNamespace(
                    id="00000000-0000-0000-0000-000000000001"
                ),
            )

        self.assertIs(result, response)
        consume.assert_not_called()
        complete.assert_called_once_with(
            "00000000-0000-0000-0000-000000000001",
            "00000000-0000-0000-0000-000000000002",
        )


if __name__ == "__main__":
    unittest.main()
