import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from learning_engine import (
    FeedbackPayload,
    anonymize_legal_text,
    normalize_document_category,
    submit_analysis_feedback,
)


class LearningEngineTests(unittest.IsolatedAsyncioTestCase):
    def test_anonymize_legal_text_masks_sensitive_values(self):
        text = "PESEL 12345678901, NIP 123-456-78-90, kod 00-123, dnia 01.02.2025, 125,50 zł"

        anonymized = anonymize_legal_text(text)

        self.assertEqual(
            anonymized,
            "PESEL [PESEL], NIP [NIP], kod [KOD_POCZTOWY], dnia [DATA], [KWOTA]",
        )

    def test_normalize_document_category_matches_sender_name_to_canonical_category(self):
        self.assertEqual(
            normalize_document_category("Zakład Ubezpieczeń Społecznych - Oddział"),
            "ZUS",
        )
        self.assertEqual(normalize_document_category("urząd skarbowy"), "US")

    async def test_negative_feedback_is_not_saved(self):
        payload = FeedbackPayload(
            document_category="Wezwanie",
            tone="formalny",
            issue_summary="Opis",
            final_response_text="Odpowiedź",
            is_positive=False,
        )

        with (
            patch("learning_engine.get_current_user", new_callable=AsyncMock),
            patch("learning_engine.get_supabase_client") as get_client,
        ):
            result = await submit_analysis_feedback(payload, "Bearer token")

        self.assertEqual(result, {"status": "noted_for_review"})
        get_client.assert_not_called()

    async def test_positive_feedback_saves_only_anonymized_text(self):
        rpc = SimpleNamespace(execute=lambda: None)
        rpc_call = lambda name, params: (
            setattr(rpc, "name", name),
            setattr(rpc, "params", params),
            rpc,
        )[-1]
        client = SimpleNamespace(rpc=rpc_call)
        payload = FeedbackPayload(
            document_category="Zakład Ubezpieczeń Społecznych - Oddział",
            tone="formalny",
            issue_summary="PESEL 12345678901",
            final_response_text="Żądanie 123,50 PLN",
            is_positive=True,
        )

        with (
            patch("learning_engine.get_current_user", new_callable=AsyncMock),
            patch("learning_engine.get_supabase_client", return_value=client),
        ):
            result = await submit_analysis_feedback(payload, "Bearer token")

        self.assertEqual(result, {"status": "pattern_learned"})
        self.assertEqual(rpc.name, "record_ai_learned_pattern_feedback")
        self.assertEqual(rpc.params["p_document_category"], "ZUS")
        self.assertEqual(rpc.params["p_anonymized_issue"], "PESEL [PESEL]")
        self.assertEqual(rpc.params["p_winning_argument"], "Żądanie [KWOTA]")


if __name__ == "__main__":
    unittest.main()
