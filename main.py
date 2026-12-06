import os
import re
import io
from typing import List, Literal
from fastapi import Depends, FastAPI, UploadFile, File, Form, HTTPException
from fastapi.responses import HTMLResponse, StreamingResponse
from pydantic import BaseModel, Field
from google import genai
from google.genai import types
from dotenv import load_dotenv
from docx import Document
from docx.shared import Pt, Cm
from docx.enum.text import WD_ALIGN_PARAGRAPH

from billing import billing_router, check_and_consume_credit, get_current_user

# Load the .env file relative to the location of main.py
load_dotenv(dotenv_path=os.path.join(os.path.dirname(__file__), ".env"))

# Inicjalizacja klienta Google GenAI wykonywana dopiero przy pierwszej analizie.
# Wymaga zmiennej GEMINI_API_KEY w pliku .env.
def get_genai_client():
    if not os.getenv("GEMINI_API_KEY"):
        raise RuntimeError("Brak zmiennej GEMINI_API_KEY w pliku .env")
    return genai.Client(api_key=os.getenv("GEMINI_API_KEY"))

client = None

app = FastAPI(title="Klero Core API", version="1.1.0")
app.include_router(billing_router)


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
    projekt_pisma: ProjektPisma

class ExportDocxRequest(BaseModel):
    miejscowosc_i_data: str
    nadawca_dane: str
    adresat_dane: str
    znak_sprawy: str
    tytul_pisma: str
    tresc_wlasciwa: str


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
Twoim zadaniem jest przeanalizowanie przesłanego skanu/PDF dokumentu oraz dostarczenie bezkompromisowej, pragmatycznej analizy i gotowego projektu pisma.

ZASADY METODOLOGII KLERO:
1. ZERO URZĘDOWEGO BEŁKOTU W PODSUMOWANIU: Wyjaśnij wprost: kto pisze, czego żąda, ile jest czasu na reakcję i jakie są realne konsekwencje braku odpowiedzi.
2. KRYTYCZNY AUDYT NADAWCY (SZUKANIE HAKÓW): Nie zakładaj, że urząd, sąd lub firma windykacyjna mają rację. Aktywnie szukaj braków formalnych, braku właściwej podstawy prawnej, naruszeń zasad postępowania (np. art. 7, 8, 9, 77, 107 KPA), przedawnienia roszczeń lub przerzucania ciężaru dowodu na obywatela.
3. STRATEGIA PROCESOWA: Dobierz najbardziej opłacalny ruch (np. sprzeciw od nakazu zapłaty, wniosek o uzupełnienie/doprecyzowanie wezwania, odwołanie od decyzji, wniosek o umorzenie lub raty).
4. PRECYZJA PISMA: Projekt pisma ma być stanowczy, merytoryczny, pozbawiony emocji i oparty wyłącznie na faktach, sygnaturach i przepisach prawa.
5. BRAK HALUCYNACJI: Jeśli jakiejś daty, kwoty lub sygnatury nie widać na dokumencie, wstaw czytelny znacznik [DO UZUPEŁNIENIA] i dodaj pytanie na listę brakujących informacji. Nigdy nie zmyślaj artykułów ustaw ani sygnatur.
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

    has_credit = check_and_consume_credit(user.id)
    if not has_credit:
        raise HTTPException(
            status_code=402,
            detail=(
                "Osiągnięto limit analiz (10/mies. dla konta prywatnego, "
                "20/mies. dla firm) lub brak wolnych kredytów."
            ),
        )

    opis_tonu = {
        "dyplomatyczny": "Ugodowy, uprzejmy, nastawiony na współpracę, rozłożenie na raty lub polubowne załatwienie sprawy.",
        "formalny": "Zdecydowany, profesjonalny, rzeczowy, punktujący podstawy prawne bez zbędnej uprzejmości.",
        "twardy_procesowy": "Bezkompromisowy, procesowy, twardo punktujący każde uchybienie organu/wierzyciela, wzywający do natychmiastowego umorzenia lub oddalenia roszczeń."
    }

    user_prompt = f"""
    Przeanalizuj załączony dokument urzędowy/prawny.
    Wymagany styl projektu odpowiedzi: {tone.upper()} ({opis_tonu[tone]}).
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

        # Zabezpieczenie RODO w wygenerowanej treści
        wynik.projekt_pisma.tresc_wlasciwa = maskuj_dane_wrazliwe(wynik.projekt_pisma.tresc_wlasciwa)

        return wynik

    except Exception as e:
        raise HTTPException(status_code=500, detail=f"Błąd przetwarzania silnika Klero: {str(e)}")


# ==========================================
# 5. ENDPOINT EKSPORTU DO GOTOWEGO PLIKU DOCX
# ==========================================

@app.post("/api/v1/export-docx")
async def export_docx(data: ExportDocxRequest):
    """Generuje sformatowane pismo urzędowe/procesowe w formacie .docx."""
    doc = Document()

    for section in doc.sections:
        section.top_margin = Cm(2.5)
        section.bottom_margin = Cm(2.5)
        section.left_margin = Cm(2.5)
        section.right_margin = Cm(2.5)

    style = doc.styles["Normal"]
    style.font.name = "Times New Roman"
    style.font.size = Pt(12)

    p_date = doc.add_paragraph(data.miejscowosc_i_data)
    p_date.alignment = WD_ALIGN_PARAGRAPH.RIGHT

    p_sender = doc.add_paragraph()
    p_sender.alignment = WD_ALIGN_PARAGRAPH.LEFT
    run_sender = p_sender.add_run(data.nadawca_dane)
    run_sender.bold = True

    table = doc.add_table(rows=1, cols=2)
    table.autofit = False
    table.columns[0].width = Cm(8.0)
    table.columns[1].width = Cm(8.0)
    p_recipient = table.cell(0, 1).paragraphs[0]
    run_recipient = p_recipient.add_run(data.adresat_dane)
    run_recipient.bold = True

    doc.add_paragraph()

    if data.znak_sprawy and data.znak_sprawy.strip():
        p_ref = doc.add_paragraph()
        run_ref = p_ref.add_run(data.znak_sprawy)
        run_ref.bold = True

    doc.add_paragraph()

    p_title = doc.add_paragraph()
    p_title.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run_title = p_title.add_run(data.tytul_pisma.upper())
    run_title.bold = True
    run_title.font.size = Pt(14)

    doc.add_paragraph()

    for akapit in data.tresc_wlasciwa.split("\n"):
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

    safe_filename = re.sub(r"[^a-zA-Z0-9_-]", "_", data.tytul_pisma[:30]) or "Pismo_Klero"

    return StreamingResponse(
        buffer,
        media_type="application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        headers={"Content-Disposition": f"attachment; filename={safe_filename}.docx"}
    )


# ==========================================
# 6. PROSTY INTERFEJS TESTOWY (DO TESTÓW NA ŻYWO)
# ==========================================

@app.get("/", response_class=HTMLResponse)
async def test_ui():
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
        </style>
    </head>
    <body>
        <div class="card">
            <h1>Klero Core v1.0 — Test Analizy Pisma</h1>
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
                <button type="button" class="btn-docx" id="downloadDocxBtn">Pobierz dokument Word (.docx)</button>
            </div>
        </div>

        <script>
            document.getElementById('uploadForm').addEventListener('submit', async (e) => {
                e.preventDefault();
                const loader = document.getElementById('loader');
                const resultArea = document.getElementById('resultArea');
                loader.style.display = 'block';
                resultArea.style.display = 'none';

                const formData = new FormData();
                formData.append('file', document.getElementById('fileInput').files[0]);
                formData.append('tone', document.getElementById('toneInput').value);
                formData.append('dodatkowy_kontekst', document.getElementById('contextInput').value);

                try {
                    const res = await fetch('/api/v1/analyze', { method: 'POST', body: formData });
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

                    const brakiUl = document.getElementById('brakujaceDane');
                    brakiUl.innerHTML = '';
                    data.projekt_pisma.brakujace_informacje_do_uzupelnienia.forEach(b => {
                        const li = document.createElement('li');
                        li.innerText = b;
                        brakiUl.appendChild(li);
                    });

                    const pelnePismo = `${data.projekt_pisma.miejscowosc_i_data}\n\n${data.projekt_pisma.nadawca_dane}\n\n${data.projekt_pisma.adresat_dane}\n\n${data.projekt_pisma.znak_sprawy}\n\n${data.projekt_pisma.tytul_pisma}\n\n${data.projekt_pisma.tresc_wlasciwa}`;
                    document.getElementById('trescPisma').innerText = pelnePismo;

                    // Uzupełnienie pól edycyjnych danymi z analizy
                    document.getElementById('editData').value = data.projekt_pisma.miejscowosc_i_data;
                    document.getElementById('editZnak').value = data.projekt_pisma.znak_sprawy;
                    document.getElementById('editNadawca').value = data.projekt_pisma.nadawca_dane;
                    document.getElementById('editAdresat').value = data.projekt_pisma.adresat_dane;
                    document.getElementById('editTytul').value = data.projekt_pisma.tytul_pisma;
                    document.getElementById('editTresc').value = data.projekt_pisma.tresc_wlasciwa;

                    resultArea.style.display = 'block';
                } catch (err) {
                    alert('Błąd: ' + err.message);
                } finally {
                    loader.style.display = 'none';
                }
            });

            document.getElementById('downloadDocxBtn').addEventListener('click', async () => {
                const loader = document.getElementById('loader');
                loader.style.display = 'block';

                // Pobranie wartości z pól edycyjnych
                const miejscowosc_i_data = document.getElementById('editData').value;
                const znak_sprawy = document.getElementById('editZnak').value;
                const nadawca_dane = document.getElementById('editNadawca').value;
                const adresat_dane = document.getElementById('editAdresat').value;
                const tytul_pisma = document.getElementById('editTytul').value;
                const tresc_wlasciwa = document.getElementById('editTresc').value;

                const response = await fetch('/api/v1/export-docx', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                        miejscowosc_i_data,
                        nadawca_dane,
                        adresat_dane,
                        znak_sprawy,
                        tytul_pisma,
                        tresc_wlasciwa
                    })
                });

                const blob = await response.blob();
                const url = window.URL.createObjectURL(blob);
                const a = document.createElement('a');
                a.style.display = 'none';
                a.href = url;
                a.download = 'Pismo_Klero.docx';
                document.body.appendChild(a);
                a.click();
                window.URL.revokeObjectURL(url);

                loader.style.display = 'none';
            });
        </script>
    </body>
    </html>
    """
