# Bloxorz payments backend

Mali FastAPI servis koji igri omogućava plaćanje preko Payten MSU Hosted Payment Page (HPP).
Prodaju se trajna otključavanja `retro` (Retro Mode), `colors` (Color Scheme) i
`all_levels` (svi nivoi otključani). U katalogu je i jednokratni `revive`, ali ga igra još ne koristi.

## Pokretanje

Potreban je Python 3.10+.

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
copy .env.example .env      # pa upisati MSU kredencijale
.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload --port 8000
```

Swagger stranica za ručno testiranje: http://localhost:8000/docs

### Bez Payten kredencijala (mock)

U `.env` upisati `MSU_MOCK=1`. Umesto Payten stranice otvara se naša stranica sa dugmadima
„Plati" i „Odbij", a ostatak toka (`/pay/return`, provera, polling iz igre) je isti.
Lažne transakcije postoje samo u memoriji, pa posle restarta servera ostaju samo orderi u bazi.

## Endpointi

| Ruta | Ko je zove | Šta radi |
|---|---|---|
| `GET /api/products` | igra | katalog proizvoda |
| `POST /api/orders` `{"playerId", "productId"}` | igra | pravi order i vraća `{orderId, paymentUrl, status}`; `409` ako je otključavanje već kupljeno |
| `GET /api/orders/{orderId}` | igra (polling) | `{orderId, productId, status, message}`; status je `PENDING`, `PAID` ili `FAILED` |
| `GET /api/players/{playerId}/entitlements` | igra (pri pokretanju i otvaranju shopa) | `{playerId, owned: ["retro", ...]}`; pre odgovora proverava kod MSU i neplaćene ordere iz poslednjih sat vremena |
| `POST /pay/return` | browser igrača, preko MSU | prima rezultat plaćanja i prikazuje stranicu „vrati se u igru" |

## Tok kupovine

1. Igra pozove `POST /api/orders` i otvori `paymentUrl` u browseru.
2. Igrač plati na Payten strani i MSU ga vrati na `/pay/return`.
3. Backend proveri rezultat preko `QUERYTRANSACTION` i upiše `PAID` ili `FAILED`.
4. Igra na svake 2 s zove `GET /api/orders/{orderId}`. Kad vidi `PAID`, otključa funkcionalnost.
5. Pri sledećem pokretanju igra pita `GET /api/players/{playerId}/entitlements`, pa kupljeno ostaje otključano.

Ako igrač zatvori tab pre povratka, `GET /api/orders/{orderId}` sam pita MSU (najviše jednom u 5 s).

## Napomene

- `MERCHANTPASSWORD` i `MSU_SECRET_KEY` postoje samo u `.env`, a `.env` se ne commituje.
- Ako `MSU_SECRET_KEY` nije podešen, potpis `sdSha512` se ne proverava. Plaćanje se i dalje potvrđuje preko `QUERYTRANSACTION`.
- Test okruženje i kredencijali za hakaton su u `docs/CitMit.pdf` (API `entegrasyon.asseco-see.com.tr/msu/api/v2`, HPP `…/chipcard/pay3d/{sessionToken}`). Test kartica: MC `5200190005138652`, 12/40, CVV `000`.
- `MERCHANTPAYMENTID` je `shtek-overflow-` + 16 hex znakova (31 ukupno). Oznaka tima razlikuje naše uplate od tuđih na deljenom test nalogu. Ograničenje od 20 znakova iz `CitMit.pdf` važi samo za Raiffeisen banku, a naš nalog ide preko Halk banke.
- Proba 6. 12. 2026: MSU prihvata `RETURNURL` na `http://localhost:8000`, a `SESSIONTOKEN` ne traži email, ime ni telefon kupca.
- MSU mora da vidi `PUBLIC_BASE_URL` iz browsera igrača. Ako ne prihvata `localhost`, koristiti tunel (`cloudflared tunnel --url http://localhost:8000`) i njegov URL upisati u `PUBLIC_BASE_URL`.
- Baza je fajl `payments.db` (SQLite) i pravi se sama pri pokretanju.
