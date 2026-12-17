import unittest
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi import HTTPException, UploadFile
from fastapi.testclient import TestClient
from starlette.datastructures import Headers

import main
from learning_engine import FeedbackPayload, submit_analysis_feedback


class LearningEngineTests(unittest.IsolatedAsyncioTestCase):
    async def test_old_client_gets_explicit_unavailable_response(self):
        body = {
            "document_category": "ZUS",
            "tone": "formalny",
            "issue_summary": "Przykładowy opis",
            "final_response_text": "Przykładowa odpowiedź",
            "is_positive": True,
        }
        with patch("learning_engine.get_current_user", new_callable=AsyncMock):
            with TestClient(main.app) as client:
                response = client.post(
                    "/api/v1/learning/feedback",
                    headers={"Authorization": "Bearer token"},
                    json=body,
                )
        self.assertEqual(response.status_code, 503)
        self.assertIn("tymczasowo niedostępne", response.json()["detail"])

    async def test_feedback_is_unavailable_for_both_ratings(self):
        for is_positive in (True, False):
            with self.subTest(is_positive=is_positive):
                payload = FeedbackPayload(
                    document_category="ZUS",
                    tone="formalny",
                    issue_summary="Dane osobowe w opisie",
                    final_response_text="Dane osobowe w odpowiedzi",
                    is_positive=is_positive,
                )
                with patch(
                    "learning_engine.get_current_user", new_callable=AsyncMock
                ) as authenticate:
                    with self.assertRaises(HTTPException) as error:
                        await submit_analysis_feedback(payload, "Bearer token")

                authenticate.assert_awaited_once_with("Bearer token")
                self.assertEqual(error.exception.status_code, 503)
                self.assertIn("tymczasowo niedostępne", error.exception.detail)

    async def test_feedback_requires_authentication(self):
        payload = FeedbackPayload(
            document_category="ZUS",
            tone="formalny",
            issue_summary="Opis",
            final_response_text="Odpowiedź",
            is_positive=True,
        )
        with patch(
            "learning_engine.get_current_user",
            new_callable=AsyncMock,
            side_effect=HTTPException(status_code=401),
        ):
            with self.assertRaises(HTTPException) as error:
                await submit_analysis_feedback(payload, None)
        self.assertEqual(error.exception.status_code, 401)

    async def test_analysis_uses_only_base_system_instruction(self):
        upload = UploadFile(
            filename="document.pdf",
            file=BytesIO(b"pdf"),
            headers=Headers({"content-type": "application/pdf"}),
        )
        result = SimpleNamespace(
            projekt_pisma=SimpleNamespace(tresc_wlasciwa="Przykładowa treść")
        )
        client = MagicMock()
        client.models.generate_content.return_value = SimpleNamespace(
            text="{}", usage_metadata=None, model_version="test"
        )
        with (
            patch.object(main, "client", client),
            patch.object(main, "consume_quota", return_value={"allowed": True}),
            patch.object(main.AnalizaKleroResponse, "model_validate_json", return_value=result),
            patch.object(main, "log_business_event"),
        ):
            actual = await main.analyze_document(
                file=upload,
                tone="formalny",
                dodatkowy_kontekst="",
                user=SimpleNamespace(id="test-user"),
            )

        self.assertIs(actual, result)
        config = client.models.generate_content.call_args.kwargs["config"]
        self.assertEqual(config.system_instruction, main.SYSTEM_INSTRUCTION_KLERO)


if __name__ == "__main__":
    unittest.main()
