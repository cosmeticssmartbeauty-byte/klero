import os
import re
import io
import logging
import math
from typing import List, Literal
from uuid import UUID, uuid4
from fastapi import Depends, FastAPI, UploadFile, File, Form, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse, StreamingResponse
from pydantic import BaseModel, Field
from google import genai
from google.genai import types
from dotenv import load_dotenv
from docx import Document
from docx.shared import Pt, Cm
from docx.enum.text import WD_ALIGN_PARAGRAPH

from billing import (
    billing_router,
    complete_docx_reservation,
    consume_quota,
    get_current_user,
    log_business_event,
    release_quota,
    reserve_docx_draft,
    standard_promotion_active,
)
from learning_engine import learning_router

# Load the .env file relative to the location of main.py
load_dotenv(dotenv_path=os.path.join(os.path.dirname(__file__), ".env"))

# Inicjalizacja klienta Google GenAI wykonywana dopiero przy pierwszej analizie.
# Wymaga zmiennej GEMINI_API_KEY w pliku .env.
def get_genai_client():
    if not os.getenv("GEMINI_API_KEY"):
        raise RuntimeError("Brak zmiennej GEMINI_API_KEY w pliku .env")
    return genai.Client(api_key=os.getenv("GEMINI_API_KEY"))

client = None
logger = logging.getLogger(__name__)

app = FastAPI(title="Klero Core API", version="1.1.0")

# Frontend webowy działa na innej domenie niż API; origin listy w CORS_ALLOWED_ORIGINS (po przecinku).
_cors_origins = [
    origin.strip()
    for origin in os.getenv(
        "CORS_ALLOWED_ORIGINS", "https://app.smartbeautymedia.com"
    ).split(",")
    if origin.strip()
]
app.add_middleware(
    CORSMiddleware,
    allow_origins=_cors_origins,
    allow_methods=["GET", "POST", "PUT", "DELETE", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type"],
)
app.include_router(billing_router)
app.include_router(learning_router)


def _release_quota_after_failure(
    *,
    user_id: str,
    action: Literal["analysis", "docx"],
    reservation: dict,
) -> None:
    plan = reservation.get("plan")
    period = reservation.get("period")
    if (
        plan not in {
            "free", "standard", "enterprise", "legacy_credit",
            "legacy_lifetime", "legacy_unlimited",
        }
        or not isinstance(period, str)
        or (
            plan not in {"enterprise", "legacy_unlimited"}
            and not isinstance(reservation.get("reservation_id"), str)
        )
    ):
        logger.error("Nieprawidłowa rezerwacja limitu dla użytkownika %s.", user_id)
        return

    if not release_quota(
        user_id=user_id,
        action=action,
        plan=plan,
        period=period,
        reservation_id=reservation.get("reservation_id"),
    ):
        logger.error(
            "Nie udało się zwolnić rezerwacji limitu dla użytkownika %s.",
            user_id,
        )


# ==========================================
# 1. SCHEMAT DANYCH WYJŚCIOWYCH (STRUCTURED JSON)
# ==========================================

class MetadanePisma(BaseModel):
    nadawca: str = Field(description="Pełna nazwa organu, sądu, firmy lub wierzyciela")
    sygnatura: str = Field(description="Sygnatura akt lub znak sprawy, lub 'Brak'")
    data_pisma: str = Field(description="Data widniejąca na piśmie (RRRR-MM-DD lub 'Nieczytelna')")
    rodzaj_pisma: str = Field(description="Np. Wezwanie, Decyzja administracyjna, Nakaz zapłaty, Zawiadomienie")
    pilnosc: Literal["WYSOKA", "ŚREDNIA", "NISKA"] = Field(description="Poziom pilności reakcji")

class TerminyIRyzyka(BaseModel):
    termin_odpowiedzi: str = Field(description="Ile dni i od jakiego zdarzenia (np. 14 dni od daty doręczenia)")
    rygor_prawomocnosci_lub_kary: str = Field(description="Konkretne konsekwencje braku reakcji w terminie")

class TlumaczenieNaLudzki(BaseModel):
    sedno_sprawy: str = Field(description="2-3 zdania prostym językiem: o co dokładnie chodzi w piśmie")
    co_musisz_zrobic_teraz: str = Field(description="Konkretna instrukcja działania krok po kroku")

class RekomendowanaStrategia(BaseModel):
    wybrany_kierunek: str = Field(description="Np. Sprzeciw od nakazu zapłaty / Odwołanie / Wniosek o doprecyzowanie")
    uzasadnienie_strategii: str = Field(description="Dlaczego ten ruch jest najkorzystniejszy dla użytkownika")

class ProjektPisma(BaseModel):
    tytul_pisma: str = Field(description="Nagłówek pisma, np. SPRZECIW OD NAKAZU ZAPŁATY")
    miejscowosc_i_data: str = Field(description="Np. [MIEJSCOWOŚĆ], dnia [DATA] r.")
    nadawca_dane: str = Field(description="Blok danych użytkownika z placeholderami do uzupełnienia")
    adresat_dane: str = Field(description="Pełna nazwa i adres organu wyciągnięte z dokumentu")
    znak_sprawy: str = Field(description="Dotyczy: [SYGNATURA]")
    tresc_wlasciwa: str = Field(description="Gotowa, profesjonalna treść pisma podzielona na Wstęp, Żądania/Wnioski, Uzasadnienie i Załączniki")
    brakujace_informacje_do_uzupelnienia: List[str] = Field(
        description="Lista pytań do użytkownika o brakujące dane (np. data odbioru listu, numer umowy, potwierdzenie zapłaty)"
    )

class AnalizaKleroResponse(BaseModel):
    metadane: MetadanePisma
    terminy_i_ryzyka: TerminyIRyzyka
    tlumaczenie_na_ludzki: TlumaczenieNaLudzki
    audyt_bledow_i_hakow: List[str] = Field(
        description="Wykryte błędy formalne, brak podstawy prawnej, przerzucanie ciężaru dowodu lub niejasności nadawcy"
    )
    rekomendowana_strategia: RekomendowanaStrategia

class ExportDocxRequest(BaseModel):
    miejscowosc_i_data: str
    nadawca_dane: str
    adresat_dane: str
    znak_sprawy: str
    tytul_pisma: str
    tresc_wlasciwa: str
    reservation_id: UUID | None = None


class GenerateDraftResponse(BaseModel):
    projekt_pisma: ProjektPisma
    reservation_id: UUID | None = None


_TONE_DESCRIPTIONS = {
    "dyplomatyczny": "Ugodowy, uprzejmy, nastawiony na współpracę, rozłożenie na raty lub polubowne załatwienie sprawy.",
    "formalny": "Zdecydowany, profesjonalny, rzeczowy, punktujący podstawy prawne bez zbędnej uprzejmości.",
    "twardy_procesowy": "Bezkompromisowy, procesowy, twardo punktujący każde uchybienie organu/wierzyciela, wzywający do natychmiastowego umorzenia lub oddalenia roszczeń.",
}


def _optional_nonnegative_rate(variable_name: str) -> float | None:
    value = os.getenv(variable_name)
    if not value:
        return None
    try:
        rate = float(value)
    except ValueError:
        logger.error("%s must be a non-negative number.", variable_name)
        return None
    if not math.isfinite(rate) or rate < 0:
        logger.error("%s must be a finite non-negative number.", variable_name)
        return None
    return rate


def _estimate_gemini_cost_pln(
    prompt_tokens: int | None,
    output_tokens: int | None,
) -> float | None:
    input_rate = _optional_nonnegative_rate(
        "GEMINI_INPUT_USD_PER_MILLION_TOKENS"
    )
    output_rate = _optional_nonnegative_rate(
        "GEMINI_OUTPUT_USD_PER_MILLION_TOKENS"
    )
    usd_to_pln = _optional_nonnegative_rate("USD_TO_PLN_RATE")
    if (
        prompt_tokens is None
        or output_tokens is None
        or input_rate is None
        or output_rate is None
        or usd_to_pln is None
    ):
        return None
    usd_cost = (
        prompt_tokens * input_rate + output_tokens * output_rate
    ) / 1_000_000
    return round(usd_cost * usd_to_pln, 6)


# ==========================================
# 2. MODUŁ ANONIMIZACJI RODO (OCHRONA DANYCH)
# ==========================================

def maskuj_dane_wrazliwe(tekst: str) -> str:
    """Maskuje numery PESEL, NIP oraz polskie numery rachunków bankowych w tekście wyjściowym/logach."""
    # Maskowanie 11-cyfrowego PESEL
    tekst = re.sub(r'\b\d{11}\b', '[PESEL_UKRYTY]', tekst)
    # Maskowanie NIP (format XXX-XXX-XX-XX lub 10 cyfr po słowie NIP)
    tekst = re.sub(r'(?i)(NIP[:\s]*)\d{3}[-\s]?\d{3}[-\s]?\d{2}[-\s]?\d{2}', r'\1[NIP_UKRYTY]', tekst)
    # Maskowanie 26-cyfrowego numeru konta bankowego (NRB)
    tekst = re.sub(r'\b\d{2}[\s]?\d{4}[\s]?\d{4}[\s]?\d{4}[\s]?\d{4}[\s]?\d{4}[\s]?\d{4}\b', '[KONTO_BANKOWE_UKRYTE]', tekst)
    return tekst


# ==========================================
# 3. SYSTEM PROMPT (MÓZG KLERO CORE)
# ==========================================

SYSTEM_INSTRUCTION_KLERO = """
Jesteś Klero Core – wyspecjalizowanym silnikiem analizy pism urzędowych, sądowych i windykacyjnych w Polsce.
Twoim zadaniem jest przeanalizowanie przesłanego skanu/PDF dokumentu oraz dostarczenie rzetelnej, ostrożnej analizy lub – gdy jest wymagany – roboczego projektu pisma opartego na dostępnych faktach. Projekt nie jest gotowy do wysłania bez uzupełnienia braków i weryfikacji przez Użytkownika.

ZASADY METODOLOGII KLERO:
1. ZERO URZĘDOWEGO BEŁKOTU W PODSUMOWANIU: Wyjaśnij wprost: kto pisze, czego żąda, ile jest czasu na reakcję i jakie są realne konsekwencje braku odpowiedzi.
2. KRYTYCZNY, ALE BEZSTRONNY AUDYT: Wskazuj konkretne braki i niejasności widoczne w dokumencie. Odróżniaj fakty z dokumentu od twierdzeń nadawcy, wniosków i hipotez. Brak informacji na skanie oznacza tylko, że nie jest widoczna — nie dowodzi, że nie istnieje w pełnym dokumencie lub załącznikach. Jeśli materiał jest fragmentem albo nie wiadomo, czy jest kompletny, nie uznawaj braku uzasadnienia, dowodów lub pouczenia za wadę dokumentu; wskaż, że nie da się tego ocenić na podstawie fragmentu.
3. TERMINY: Podaj okres i zdarzenie rozpoczynające jego bieg zgodnie z dokumentem. Nie utożsamiaj daty pisma z datą doręczenia i nie wyliczaj samodzielnie końcowej daty kalendarzowej. Jeśli dokument podaje konkretną datę końcową, zaznacz, że jest to data wskazana w dokumencie, a nie niezależnie zweryfikowana. Przy braku daty doręczenia poproś o nią. Nie dodawaj do projektu własnego terminu na odpowiedź lub zapłatę, jeśli nie podał go Użytkownik ani nie wynika on z pewnej, właściwej podstawy prawnej.
4. STRATEGIA: Dobierz proporcjonalny następny krok. Nie zakładaj automatycznie, że należy zaskarżyć decyzję, kwestionować cały dług lub żądać oddalenia roszczenia.
5. PODSTAWY PRAWNE: Nie wymyślaj przepisów ani sygnatur. Nie przedstawiaj przepisu jako zweryfikowanego tylko dlatego, że przywołuje go dokument. Jeśli nie możesz potwierdzić jego trafności, oznacz podstawę jako wymagającą weryfikacji zamiast zgadywać.
6. PRECYZJA PISMA: Projekt ma być rzeczowy i oparty na faktach, sygnaturach i przepisach, których zastosowanie wynika z dokumentu lub przekazanego kontekstu. Możliwe naruszenie przedstawiaj jako kwestię do weryfikacji, a nie stwierdzony zarzut.
7. STANOWISKO UŻYTKOWNIKA: Nie pisz w pierwszej osobie, że Użytkownik kwestionuje roszczenie, zaprzecza faktom, nie zawarł umowy, nie otrzymał pisma lub poniósł szkodę, jeśli nie wynika to wprost z przekazanego kontekstu. Gdy potrzebne jest stanowisko lub uzasadnienie Użytkownika, wstaw w projekcie wyłącznie [STANOWISKO UŻYTKOWNIKA DO UZUPEŁNIENIA] i dodaj konkretne pytanie. Jeśli nie podano powodów zaskarżenia ani oczekiwanego rozstrzygnięcia, nie formułuj zarzutów ani żądań za Użytkownika; użyj [ZARZUTY DO UZUPEŁNIENIA] i [ŻĄDANIE DO WYBORU]. Nie wpisuj domyślnie „naruszenia przepisów”, „błędnego ustalenia faktów”, „kwestionuję roszczenie” ani żądania oddalenia powództwa. Nie żądaj automatycznie dokumentów, wyjaśnień ani innych działań od nadawcy tylko dlatego, że czegoś nie widać w skanie; przy nieznanym oczekiwanym działaniu wstaw sam placeholder [ŻĄDANIE DO WYBORU], bez przykładowego żądania w treści.
8. BRAK HALUCYNACJI: Jeśli daty, kwoty, dowodu lub sygnatury nie widać na dokumencie, zaznacz brak widocznej informacji i użyj [DO UZUPEŁNIENIA]; nie wnioskuj z tego, że dana informacja lub dowód nie istnieje. Nigdy nie zmyślaj artykułów ustaw ani sygnatur.
"""


# ==========================================
# 4. ENDPOINT ANALIZY DOKUMENTU
# ==========================================

@app.post("/api/v1/analyze", response_model=AnalizaKleroResponse)
async def analyze_document(
    file: UploadFile = File(...),
    tone: Literal["dyplomatyczny", "formalny", "twardy_procesowy"] = Form("formalny"),
    dodatkowy_kontekst: str = Form(""),
    user=Depends(get_current_user),
):
    allowed_types = ["application/pdf", "image/jpeg", "image/png", "image/webp"]
    if file.content_type not in allowed_types:
        raise HTTPException(status_code=400, detail="Obsługiwane formaty: PDF, JPG, PNG, WEBP.")

    file_bytes = await file.read()

    # Limit rozmiaru pliku dla bezpieczeństwa MVP (np. 15 MB)
    if len(file_bytes) > 15 * 1024 * 1024:
        raise HTTPException(status_code=400, detail="Plik jest za duży (maksymalnie 15 MB).")

    reservation = consume_quota(str(user.id), "analysis")

    user_prompt = f"""
    Przeanalizuj załączony dokument urzędowy/prawny.
    Zwróć wyłącznie raport analityczny, bez projektu pisma.
    Wymagany styl komunikacji: {tone.upper()} ({_TONE_DESCRIPTIONS[tone]}).
    Dodatkowe informacje od użytkownika: {dodatkowy_kontekst if dodatkowy_kontekst else "Brak dodatkowych uwag."}
    """

    try:
        # Inicjalizacja klienta GenAI przy pierwszym wywołaniu analizy
        global client
        if client is None:
            client = get_genai_client()

        response = client.models.generate_content(
            model="gemini-3.5-flash-lite",
            contents=[
                types.Part.from_bytes(
                    data=file_bytes,
                    mime_type=file.content_type,
                ),
                user_prompt,
            ],
            config=types.GenerateContentConfig(
                system_instruction=SYSTEM_INSTRUCTION_KLERO,
                response_mime_type="application/json",
                response_schema=AnalizaKleroResponse,
                temperature=0.2,  # Niska temperatura = wysoka precyzja i trzymanie się faktów
            ),
        )

        # Parsowanie odpowiedzi do modelu Pydantic
        wynik = AnalizaKleroResponse.model_validate_json(response.text)

        usage = getattr(response, "usage_metadata", None)
        prompt_tokens = getattr(usage, "prompt_token_count", None) if usage else None
        output_tokens = getattr(usage, "candidates_token_count", None) if usage else None
        log_business_event(
            event_name="analysis_completed",
            user_id=user.id,
            api_cost_pln=_estimate_gemini_cost_pln(
                prompt_tokens,
                output_tokens,
            ),
            meta={
                "model": getattr(response, "model_version", None) or "gemini-3.5-flash-lite",
                "prompt_tokens": prompt_tokens,
                "output_tokens": output_tokens,
            },
            source_key=f"analysis:{uuid4()}",
        )

        return wynik

    except HTTPException:
        _release_quota_after_failure(
            user_id=str(user.id),
            action="analysis",
            reservation=reservation,
        )
        raise
    except Exception as exc:
        _release_quota_after_failure(
            user_id=str(user.id),
            action="analysis",
            reservation=reservation,
        )
        logger.exception("Błąd przetwarzania silnika Klero")
        raise HTTPException(
            status_code=502,
            detail="Usługa analizy dokumentów jest chwilowo niedostępna.",
        ) from exc


@app.post("/api/v1/generate-draft", response_model=GenerateDraftResponse)
async def generate_draft(
    file: UploadFile = File(...),
    tone: Literal["dyplomatyczny", "formalny", "twardy_procesowy"] = Form("formalny"),
    dodatkowy_kontekst: str = Form(""),
    user=Depends(get_current_user),
):
    allowed_types = ["application/pdf", "image/jpeg", "image/png", "image/webp"]
    if file.content_type not in allowed_types:
        raise HTTPException(
            status_code=400,
            detail="Obsługiwane formaty: PDF, JPG, PNG, WEBP.",
        )

    file_bytes = await file.read()
    if len(file_bytes) > 15 * 1024 * 1024:
        raise HTTPException(
            status_code=400,
            detail="Plik jest za duży (maksymalnie 15 MB).",
        )

    reservation = reserve_docx_draft(str(user.id))
    user_prompt = f"""
    Na podstawie załączonego dokumentu przygotuj wyłącznie roboczy projekt pisma.
    Wymagany styl: {tone.upper()} ({_TONE_DESCRIPTIONS[tone]}).
    Dodatkowe informacje od użytkownika: {dodatkowy_kontekst if dodatkowy_kontekst else "Brak dodatkowych uwag."}
    Nie dopisuj faktów, zarzutów ani żądań, których nie potwierdza dokument lub kontekst.
    """

    try:
        global client
        if client is None:
            client = get_genai_client()

        response = client.models.generate_content(
            model="gemini-3.5-flash-lite",
            contents=[
                types.Part.from_bytes(
                    data=file_bytes,
                    mime_type=file.content_type,
                ),
                user_prompt,
            ],
            config=types.GenerateContentConfig(
                system_instruction=SYSTEM_INSTRUCTION_KLERO,
                response_mime_type="application/json",
                response_schema=ProjektPisma,
                temperature=0.2,
            ),
        )
        projekt = ProjektPisma.model_validate_json(response.text)
        projekt.tresc_wlasciwa = maskuj_dane_wrazliwe(
            projekt.tresc_wlasciwa
        )

        usage = getattr(response, "usage_metadata", None)
        prompt_tokens = getattr(usage, "prompt_token_count", None) if usage else None
        output_tokens = getattr(usage, "candidates_token_count", None) if usage else None
        log_business_event(
            event_name="draft_generated",
            user_id=user.id,
            api_cost_pln=_estimate_gemini_cost_pln(
                prompt_tokens,
                output_tokens,
            ),
            meta={
                "model": getattr(response, "model_version", None)
                or "gemini-3.5-flash-lite",
                "prompt_tokens": prompt_tokens,
                "output_tokens": output_tokens,
            },
            source_key=f"draft:{uuid4()}",
        )
        return GenerateDraftResponse(
            projekt_pisma=projekt,
            reservation_id=reservation.get("reservation_id"),
        )
    except HTTPException:
        _release_quota_after_failure(
            user_id=str(user.id),
            action="docx",
            reservation=reservation,
        )
        raise
    except Exception as exc:
        _release_quota_after_failure(
            user_id=str(user.id),
            action="docx",
            reservation=reservation,
        )
        logger.exception("Błąd przetwarzania projektu pisma")
        raise HTTPException(
            status_code=502,
            detail="Usługa generowania projektu pisma jest chwilowo niedostępna.",
        ) from exc


# ==========================================
# 5. ENDPOINT EKSPORTU DO GOTOWEGO PLIKU DOCX
# ==========================================

def _generate_docx_response(data: ExportDocxRequest) -> StreamingResponse:
    """Generuje sformatowane pismo urzędowe/procesowe w formacie .docx."""
    doc = Document()

    miejscowosc_i_data = maskuj_dane_wrazliwe(data.miejscowosc_i_data)
    nadawca_dane = maskuj_dane_wrazliwe(data.nadawca_dane)
    adresat_dane = maskuj_dane_wrazliwe(data.adresat_dane)
    znak_sprawy = maskuj_dane_wrazliwe(data.znak_sprawy)
    tytul_pisma = maskuj_dane_wrazliwe(data.tytul_pisma)
    tresc_wlasciwa = maskuj_dane_wrazliwe(data.tresc_wlasciwa)

    for section in doc.sections:
        section.top_margin = Cm(2.5)
        section.bottom_margin = Cm(2.5)
        section.left_margin = Cm(2.5)
        section.right_margin = Cm(2.5)

    style = doc.styles["Normal"]
    style.font.name = "Times New Roman"
    style.font.size = Pt(12)

    p_date = doc.add_paragraph(miejscowosc_i_data)
    p_date.alignment = WD_ALIGN_PARAGRAPH.RIGHT

    p_sender = doc.add_paragraph()
    p_sender.alignment = WD_ALIGN_PARAGRAPH.LEFT
    run_sender = p_sender.add_run(nadawca_dane)
    run_sender.bold = True

    table = doc.add_table(rows=1, cols=2)
    table.autofit = False
    table.columns[0].width = Cm(8.0)
    table.columns[1].width = Cm(8.0)
    p_recipient = table.cell(0, 1).paragraphs[0]
    run_recipient = p_recipient.add_run(adresat_dane)
    run_recipient.bold = True

    doc.add_paragraph()

    if znak_sprawy and znak_sprawy.strip():
        p_ref = doc.add_paragraph()
        run_ref = p_ref.add_run(znak_sprawy)
        run_ref.bold = True

    doc.add_paragraph()

    p_title = doc.add_paragraph()
    p_title.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run_title = p_title.add_run(tytul_pisma.upper())
    run_title.bold = True
    run_title.font.size = Pt(14)

    doc.add_paragraph()

    for akapit in tresc_wlasciwa.split("\n"):
        linia = akapit.strip()
        if linia:
            p_body = doc.add_paragraph(linia)
            p_body.alignment = WD_ALIGN_PARAGRAPH.JUSTIFY
            p_body.paragraph_format.line_spacing = 1.15
            p_body.paragraph_format.space_after = Pt(6)

    doc.add_paragraph()
    doc.add_paragraph()

    p_sign = doc.add_paragraph("......................................................\n(czytelny podpis)")
    p_sign.alignment = WD_ALIGN_PARAGRAPH.RIGHT

    buffer = io.BytesIO()
    doc.save(buffer)
    buffer.seek(0)

    safe_filename = re.sub(r"[^a-zA-Z0-9_-]", "_", tytul_pisma[:30]) or "Pismo_Klero"

    return StreamingResponse(
        buffer,
        media_type="application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        headers={"Content-Disposition": f"attachment; filename={safe_filename}.docx"}
    )


@app.post("/api/v1/export-docx")
async def export_docx(
    data: ExportDocxRequest,
    user=Depends(get_current_user),
):
    if data.reservation_id is not None:
        try:
            response = _generate_docx_response(data)
        except HTTPException:
            raise
        except Exception as exc:
            logger.exception("Błąd generowania pliku DOCX")
            raise HTTPException(
                status_code=502,
                detail="Usługa eksportu DOCX jest chwilowo niedostępna.",
            ) from exc

        complete_docx_reservation(
            str(user.id),
            str(data.reservation_id),
        )
        return response

    reservation = consume_quota(str(user.id), "docx")

    try:
        return _generate_docx_response(data)
    except HTTPException:
        _release_quota_after_failure(
            user_id=str(user.id),
            action="docx",
            reservation=reservation,
        )
        raise
    except Exception as exc:
        _release_quota_after_failure(
            user_id=str(user.id),
            action="docx",
            reservation=reservation,
        )
        logger.exception("Błąd generowania pliku DOCX")
        raise HTTPException(
            status_code=502,
            detail="Usługa eksportu DOCX jest chwilowo niedostępna.",
        ) from exc


# ==========================================
# 6. PROSTY INTERFEJS TESTOWY (DO TESTÓW NA ŻYWO)
# ==========================================

@app.get("/", response_class=HTMLResponse)
async def test_ui():
    promotion_cards = """
                        <div class="plan">
                            <span class="plan-name">3 miesiące</span>
                            <span class="plan-price">64,99 zł</span>
                            <span class="plan-discount">RABAT OK. 13,35%</span>
                        </div>
                        <div class="plan">
                            <span class="plan-name">6 miesięcy</span>
                            <span class="plan-price">104,99 zł</span>
                            <span class="plan-discount">RABAT 30%</span>
                        </div>
                        <div class="plan featured">
                            <span class="plan-name">12 miesięcy</span>
                            <span class="plan-price">149,99 zł</span>
                            <span class="plan-discount">RABAT 50%</span>
                        </div>
    """ if standard_promotion_active() else ""
    return """
    <!DOCTYPE html>
    <html lang="pl">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>Klero Core — Panel Testowy Silnika</title>
        <style>
            body { font-family: system-ui, -apple-system, sans-serif; max-width: 900px; margin: 30px auto; padding: 0 20px; background: #f4f6f9; color: #1e293b; }
            .card { background: white; padding: 24px; border-radius: 12px; box-shadow: 0 2px 8px rgba(0,0,0,0.06); margin-bottom: 20px; }
            h1 { color: #0f172a; margin-top: 0; }
            label { font-weight: 600; display: block; margin: 12px 0 6px; }
            input, select, textarea { width: 100%; padding: 10px; border: 1px solid #cbd5e1; border-radius: 8px; box-sizing: border-box; font-size: 15px; }
            button { background: #2563eb; color: white; border: none; padding: 14px 24px; border-radius: 8px; font-size: 16px; font-weight: 600; cursor: pointer; margin-top: 16px; width: 100%; }
            button:hover { background: #1d4ed8; }
            .badge { display: inline-block; padding: 4px 10px; border-radius: 6px; font-weight: bold; font-size: 13px; background: #fee2e2; color: #991b1b; }
            pre { background: #f8fafc; padding: 16px; border-radius: 8px; border: 1px solid #e2e8f0; white-space: pre-wrap; font-family: inherit; line-height: 1.5; }
            .loader { display: none; text-align: center; font-weight: bold; color: #2563eb; margin: 20px 0; }
            .grid-2 { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; }
            .btn-docx { background: #059669; }
            .btn-docx:hover { background: #047857; }
            .screen-label { display: inline-block; margin-bottom: 10px; padding: 4px 9px; border-radius: 999px; background: #dbeafe; color: #1d4ed8; font-size: 12px; font-weight: 800; letter-spacing: .04em; }
            .usage-counter { display: flex; align-items: center; justify-content: space-between; gap: 16px; margin: 18px 0 8px; padding: 14px 16px; border-radius: 12px; background: #eff6ff; border: 1px solid #bfdbfe; }
            .usage-counter strong { display: block; color: #1e3a8a; font-size: 16px; }
            .usage-counter span { color: #475569; font-size: 13px; }
            .usage-number { flex: 0 0 auto; color: #1d4ed8; font-size: 28px; font-weight: 900; }
            .pricing-box { margin: 18px 0; padding: 16px; border-radius: 14px; background: #f8fafc; border: 1px solid #e2e8f0; }
            .docx-price { display: flex; justify-content: space-between; align-items: center; gap: 12px; padding-bottom: 14px; border-bottom: 1px solid #e2e8f0; }
            .docx-price strong { color: #0f172a; font-size: 15px; }
            .docx-price span { color: #059669; font-size: 20px; font-weight: 900; }
            .plans-title { margin: 14px 0 10px; color: #0f172a; font-size: 15px; }
            .plans-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 10px; }
            .plan { padding: 12px; border-radius: 10px; background: white; border: 1px solid #cbd5e1; }
            .plan.featured { border-color: #2563eb; box-shadow: 0 0 0 1px #2563eb; }
            .plan-name { display: block; color: #334155; font-size: 12px; font-weight: 700; }
            .plan-price { display: block; margin-top: 4px; color: #0f172a; font-size: 18px; font-weight: 900; }
            .plan-discount { display: inline-block; margin-top: 6px; padding: 3px 7px; border-radius: 999px; background: #dcfce7; color: #166534; font-size: 10px; font-weight: 800; }
            @media (max-width: 560px) { .plans-grid { grid-template-columns: 1fr; } }
        </style>
    </head>
    <body>
        <div class="card">
            <span class="screen-label">EKRAN 1</span>
            <h1>Klero Core v1.0 — Test Analizy Pisma</h1>
            <div class="usage-counter">
                <div>
                    <strong>5 darmowych analiz miesięcznie</strong>
                    <span>Limit odnowi się na początku następnego miesiąca.</span>
                </div>
            </div>
            <label for="accessToken">Token dostępu użytkownika (panel testowy):</label>
            <input type="password" id="accessToken" autocomplete="off" required>
            <form id="uploadForm">
                <label>1. Wgraj zdjęcie pisma (JPG/PNG) lub plik PDF:</label>
                <input type="file" id="fileInput" accept=".pdf,.jpg,.jpeg,.png,.webp" required>

                <label>2. Wybierz ton odpowiedzi:</label>
                <select id="toneInput">
                    <option value="formalny">Formalny i rzeczowy (standard)</option>
                    <option value="twardy_procesowy">Twardy / Procesowy (sprzeciwy, punktowanie błędów)</option>
                    <option value="dyplomatyczny">Dyplomatyczny / Ugodowy (raty, umorzenie, prośba)</option>
                </select>

                <label>3. Dodatkowy kontekst (opcjonalnie, np. "Odebrałem list wczoraj, dług jest spłacony"):</label>
                <textarea id="contextInput" rows="3" placeholder="Wpisz dodatkowe fakty znane tylko Tobie..."></textarea>

                <button type="submit">Analizuj pismo silnikiem Klero</button>
            </form>
            <div class="loader" id="loader">Trwa analiza dokumentu i szukanie luk prawnych... (ok. 5–12 sek.)</div>
        </div>

        <div id="resultArea" style="display:none;">
            <div class="card">
                <span class="badge" id="pilnoscBadge"></span>
                <h2 id="tytulSprawy"></h2>
                <p><strong>Nadawca:</strong> <span id="nadawca"></span> | <strong>Sygnatura:</strong> <span id="sygnatura"></span></p>
                <p><strong>Termin na reakcję:</strong> <span id="termin" style="color:#dc2626; font-weight:bold;"></span></p>
                <p><strong>Ryzyko braku reakcji:</strong> <span id="ryzyko"></span></p>
            </div>

            <div class="card">
                <h3>Tłumaczenie na ludzki język</h3>
                <p id="sedno"></p>
                <p><strong>Co robić teraz:</strong> <span id="coRobic"></span></p>
            </div>

            <div class="card">
                <h3>Audyt błędów urzędu / słabych punktów pisma</h3>
                <ul id="listaBledow"></ul>
                <p><strong>Rekomendowana strategia:</strong> <span id="strategia"></span></p>
            </div>

            <div class="card">
                <p>Pełny projekt jest dostępny po potwierdzeniu aktywnej subskrypcji lub dostępnego pobrania DOCX. Rezerwacja pobrania jest ważna przez 60 minut.</p>
                <button type="button" id="generateDraftBtn">Wygeneruj pełny projekt pisma</button>
            </div>

            <div class="card" id="draftArea" style="display:none;">
                <span class="screen-label">EKRAN 3</span>
                <h3>Uzupełnij dane i wygeneruj plik Word (.docx)</h3>
                <ul id="brakujaceDane" style="color:#b45309;"></ul>
                <div class="grid-2">
                    <div><label>Miejscowość i data:</label><input type="text" id="editData"></div>
                    <div><label>Znak sprawy / Sygnatura:</label><input type="text" id="editZnak"></div>
                </div>
                <div class="grid-2">
                    <div><label>Twoje dane (Nadawca):</label><textarea id="editNadawca" rows="4"></textarea></div>
                    <div><label>Dane organu (Adresat):</label><textarea id="editAdresat" rows="4"></textarea></div>
                </div>
                <label>Tytuł pisma:</label><input type="text" id="editTytul">
                <label>Treść pisma:</label><textarea id="editTresc" rows="16"></textarea>
                <div class="pricing-box">
                    <div class="docx-price">
                        <strong>Pobranie jednego pliku .DOCX bez abonamentu</strong>
                        <span>2,00 zł</span>
                    </div>
                    <h4 class="plans-title">Abonament Standard — wybierz okres</h4>
                    <p>Informacja o cenach; zakup nie jest dostępny w panelu testowym.</p>
                    <div class="plans-grid">
                        <div class="plan">
                            <span class="plan-name">1 miesiąc</span>
                            <span class="plan-price">25,00 zł</span>
                        </div>
                        <!-- STANDARD_PROMOTION_CARDS -->
                    </div>
                </div>
                <button type="button" class="btn-docx" id="downloadDocxBtn">Pobierz dokument Word (.docx)</button>
            </div>
        </div>

        <script>
            let selectedDocument = null;
            let draftReservationId = null;

            function authorizationHeaders() {
                const token = document.getElementById('accessToken').value.trim();
                if (!token) throw new Error('Podaj token dostępu użytkownika.');
                return { 'Authorization': 'Bearer ' + token };
            }

            document.getElementById('uploadForm').addEventListener('submit', async (e) => {
                e.preventDefault();
                const loader = document.getElementById('loader');
                const resultArea = document.getElementById('resultArea');
                loader.style.display = 'block';
                resultArea.style.display = 'none';
                selectedDocument = document.getElementById('fileInput').files[0];
                draftReservationId = null;
                document.getElementById('draftArea').style.display = 'none';
                document.getElementById('generateDraftBtn').style.display = 'block';
                document.getElementById('downloadDocxBtn').disabled = false;
                document.getElementById('downloadDocxBtn').innerText = 'Pobierz dokument Word (.docx)';

                const formData = new FormData();
                formData.append('file', selectedDocument);
                formData.append('tone', document.getElementById('toneInput').value);
                formData.append('dodatkowy_kontekst', document.getElementById('contextInput').value);

                try {
                    const res = await fetch('/api/v1/analyze', {
                        method: 'POST',
                        headers: authorizationHeaders(),
                        body: formData
                    });
                    const data = await res.json();
                    if (!res.ok) throw new Error(data.detail || 'Błąd serwera');

                    document.getElementById('pilnoscBadge').innerText = 'PILNOŚĆ: ' + data.metadane.pilnosc;
                    document.getElementById('tytulSprawy').innerText = data.metadane.rodzaj_pisma;
                    document.getElementById('nadawca').innerText = data.metadane.nadawca;
                    document.getElementById('sygnatura').innerText = data.metadane.sygnatura;
                    document.getElementById('termin').innerText = data.terminy_i_ryzyka.termin_odpowiedzi;
                    document.getElementById('ryzyko').innerText = data.terminy_i_ryzyka.rygor_prawomocnosci_lub_kary;
                    document.getElementById('sedno').innerText = data.tlumaczenie_na_ludzki.sedno_sprawy;
                    document.getElementById('coRobic').innerText = data.tlumaczenie_na_ludzki.co_musisz_zrobic_teraz;
                    document.getElementById('strategia').innerText = data.rekomendowana_strategia.wybrany_kierunek + ' — ' + data.rekomendowana_strategia.uzasadnienie_strategii;

                    const bledyUl = document.getElementById('listaBledow');
                    bledyUl.innerHTML = '';
                    data.audyt_bledow_i_hakow.forEach(b => {
                        const li = document.createElement('li');
                        li.innerText = b;
                        bledyUl.appendChild(li);
                    });

                    resultArea.style.display = 'block';
                } catch (err) {
                    alert('Błąd: ' + err.message);
                } finally {
                    loader.style.display = 'none';
                }
            });

            document.getElementById('generateDraftBtn').addEventListener('click', async () => {
                const loader = document.getElementById('loader');
                const button = document.getElementById('generateDraftBtn');
                if (!selectedDocument) {
                    alert('Najpierw przeanalizuj dokument.');
                    return;
                }

                loader.style.display = 'block';
                button.disabled = true;
                const formData = new FormData();
                formData.append('file', selectedDocument);
                formData.append('tone', document.getElementById('toneInput').value);
                formData.append('dodatkowy_kontekst', document.getElementById('contextInput').value);

                try {
                    const response = await fetch('/api/v1/generate-draft', {
                        method: 'POST',
                        headers: authorizationHeaders(),
                        body: formData
                    });
                    const data = await response.json();
                    if (!response.ok) throw new Error(data.detail || 'Błąd serwera');

                    const project = data.projekt_pisma;
                    const brakiUl = document.getElementById('brakujaceDane');
                    brakiUl.innerHTML = '';
                    project.brakujace_informacje_do_uzupelnienia.forEach(b => {
                        const li = document.createElement('li');
                        li.innerText = b;
                        brakiUl.appendChild(li);
                    });

                    document.getElementById('editData').value = project.miejscowosc_i_data;
                    document.getElementById('editZnak').value = project.znak_sprawy;
                    document.getElementById('editNadawca').value = project.nadawca_dane;
                    document.getElementById('editAdresat').value = project.adresat_dane;
                    document.getElementById('editTytul').value = project.tytul_pisma;
                    document.getElementById('editTresc').value = project.tresc_wlasciwa;
                    draftReservationId = data.reservation_id || null;
                    document.getElementById('draftArea').style.display = 'block';
                    button.style.display = 'none';
                } catch (err) {
                    alert('Błąd: ' + err.message);
                } finally {
                    loader.style.display = 'none';
                    button.disabled = false;
                }
            });

            document.getElementById('downloadDocxBtn').addEventListener('click', async () => {
                const loader = document.getElementById('loader');
                loader.style.display = 'block';
                try {
                    // Pobranie wartości z pól edycyjnych
                    const miejscowosc_i_data = document.getElementById('editData').value;
                    const znak_sprawy = document.getElementById('editZnak').value;
                    const nadawca_dane = document.getElementById('editNadawca').value;
                    const adresat_dane = document.getElementById('editAdresat').value;
                    const tytul_pisma = document.getElementById('editTytul').value;
                    const tresc_wlasciwa = document.getElementById('editTresc').value;

                    const response = await fetch('/api/v1/export-docx', {
                        method: 'POST',
                        headers: { ...authorizationHeaders(), 'Content-Type': 'application/json' },
                        body: JSON.stringify({
                            miejscowosc_i_data,
                            nadawca_dane,
                            adresat_dane,
                            znak_sprawy,
                            tytul_pisma,
                            tresc_wlasciwa,
                            reservation_id: draftReservationId
                        })
                    });

                    if (!response.ok) {
                        const errorData = await response.json().catch(() => ({}));
                        throw new Error(errorData.detail || 'Nie udało się wygenerować pliku DOCX');
                    }

                    const blob = await response.blob();
                    const url = window.URL.createObjectURL(blob);
                    const a = document.createElement('a');
                    a.style.display = 'none';
                    a.href = url;
                    a.download = 'Pismo_Klero.docx';
                    document.body.appendChild(a);
                    a.click();
                    window.URL.revokeObjectURL(url);
                    document.body.removeChild(a);
                    if (draftReservationId) {
                        document.getElementById('downloadDocxBtn').disabled = true;
                        document.getElementById('downloadDocxBtn').innerText = 'Pobrano dokument DOCX';
                    }
                } catch (err) {
                    alert('Błąd eksportu: ' + err.message);
                } finally {
                    loader.style.display = 'none';
                }
            });
        </script>
    </body>
    </html>
    """.replace("<!-- STANDARD_PROMOTION_CARDS -->", promotion_cards)
